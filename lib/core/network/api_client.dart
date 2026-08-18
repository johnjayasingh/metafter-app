import 'package:amazon_cognito_identity_dart_2/cognito.dart'
    show CognitoClientException;
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import 'api_endpoints.dart';
import 'api_exceptions.dart';
import '../auth/cognito_auth_service.dart';

/// Debug-only request logging. Release builds stay silent.
void _log(String message) {
  if (kDebugMode) debugPrint(message);
}

/// Never log credentials — replaces the Authorization value wholesale.
Map<String, dynamic> _redactedHeaders(Map<String, dynamic> headers) => {
      for (final e in headers.entries)
        e.key: e.key.toLowerCase() == 'authorization' ? '<redacted>' : e.value,
    };

class ApiClient {
  static final ApiClient _instance = ApiClient._internal();
  factory ApiClient() => _instance;
  ApiClient._internal();

  late Dio _dio;
  final CognitoAuthService _auth = CognitoAuthService.instance;
  bool _retriedAuth = false;
  Function()? onSessionTimeout;

  void initialize() {
    _dio = Dio(
      BaseOptions(
        baseUrl: ApiEndpoints.baseUrl,
        connectTimeout: const Duration(seconds: 15),
        receiveTimeout: const Duration(seconds: 30),
        headers: {
          'Content-Type': 'application/json',
          'Accept': 'application/json',
        },
      ),
    );

    // Add interceptors
    _dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: _onRequest,
        onError: _onError,
        onResponse: _onResponse,
      ),
    );
  }

  Future<void> _onRequest(
    RequestOptions options,
    RequestInterceptorHandler handler,
  ) async {
    // Attach the Cognito ID token (the API Gateway authorizer + handlers
    // read claims.sub from it). getSession() refreshes silently if expired.
    final token = await _auth.idToken();
    if (token != null && token.isNotEmpty) {
      options.headers['Authorization'] = 'Bearer $token';
    }

    _log('🚀 REQUEST[${options.method}] => PATH: ${options.path}');
    _log('🌐 BASE URL: ${options.baseUrl}');
    _log('📍 FULL URL: ${options.uri}');
    _log('📦 REQUEST BODY: ${options.data}');
    _log('🔑 HEADERS: ${_redactedHeaders(options.headers)}');
    return handler.next(options);
  }

  void _onResponse(
    Response response,
    ResponseInterceptorHandler handler,
  ) {
    _log('✅ RESPONSE[${response.statusCode}] => PATH: ${response.requestOptions.path}');
    _log('📦 RESPONSE DATA: ${response.data}');
    return handler.next(response);
  }

  Future<void> _onError(
    DioException error,
    ErrorInterceptorHandler handler,
  ) async {
    _log('❌ ERROR[${error.response?.statusCode}] => PATH: ${error.requestOptions.path}');
    _log('📄 ERROR TYPE: ${error.type}');
    _log('💬 ERROR MESSAGE: ${error.message}');
    if (error.response?.data != null) {
      _log('📦 ERROR DATA: ${error.response?.data}');
    }

    // Handle auth failure on 401: one forced re-fetch of the ID token and a
    // single retry. The session-timeout path (sign-out + LOCAL DATA WIPE on a
    // local-first app) fires only on a DEFINITIVE rejection — getSession()
    // completing and reporting the session gone. A thrown error here is
    // usually a flaky network mid-refresh; wiping on it destroyed every
    // message and connection on the device over a dropped packet.
    if (error.response?.statusCode == 401 && !_retriedAuth) {
      _retriedAuth = true;
      String? token;
      var definitiveRejection = false;
      try {
        token = await _auth.idToken();
        // Completed and returned nothing: no signed-in user or the refresh
        // token was rejected — genuinely signed out.
        definitiveRejection = token == null || token.isEmpty;
      } on CognitoClientException catch (e) {
        definitiveRejection = e.code == 'NotAuthorizedException';
      } catch (_) {
        // Transient (network mid-refresh) — surface the 401, keep the data.
      }
      if (token != null && token.isNotEmpty) {
        try {
          error.requestOptions.headers['Authorization'] = 'Bearer $token';
          final response = await _dio.fetch(error.requestOptions);
          _retriedAuth = false;
          return handler.resolve(response);
        } catch (_) {
          // retry failed — fall through without timing out the session
        }
      }
      _retriedAuth = false;
      if (definitiveRejection) {
        _log('❌ No valid Cognito session. Session timeout.');
        await _auth.signOut();
        if (onSessionTimeout != null) {
          onSessionTimeout!();
        }
      }
    }

    return handler.next(error);
  }

  Future<Response<T>> get<T>(
    String path, {
    Map<String, dynamic>? queryParameters,
    Options? options,
  }) async {
    try {
      return await _dio.get<T>(
        path,
        queryParameters: queryParameters,
        options: options,
      );
    } on DioException catch (e) {
      throw _handleError(e);
    }
  }

  Future<Response<T>> post<T>(
    String path, {
    dynamic data,
    Map<String, dynamic>? queryParameters,
    Options? options,
  }) async {
    try {
      return await _dio.post<T>(
        path,
        data: data,
        queryParameters: queryParameters,
        options: options,
      );
    } on DioException catch (e) {
      throw _handleError(e);
    }
  }

  Future<Response<T>> put<T>(
    String path, {
    dynamic data,
    Map<String, dynamic>? queryParameters,
    Options? options,
  }) async {
    try {
      return await _dio.put<T>(
        path,
        data: data,
        queryParameters: queryParameters,
        options: options,
      );
    } on DioException catch (e) {
      throw _handleError(e);
    }
  }

  Future<Response<T>> delete<T>(
    String path, {
    dynamic data,
    Map<String, dynamic>? queryParameters,
    Options? options,
  }) async {
    try {
      return await _dio.delete<T>(
        path,
        data: data,
        queryParameters: queryParameters,
        options: options,
      );
    } on DioException catch (e) {
      throw _handleError(e);
    }
  }

  ApiException _handleError(DioException error) {
    final statusCode = error.response?.statusCode;
    final responseData = error.response?.data;
    String? message;
    
    // Try to extract message from response
    if (responseData is Map<String, dynamic>) {
      message = responseData['message'] as String?;
    }

    // Print detailed error information
    _log('🔍 HANDLING ERROR:');
    _log('   Status Code: $statusCode');
    _log('   Message: $message');
    _log('   Error Type: ${error.type}');
    _log('   Path: ${error.requestOptions.path}');
    _log('   Method: ${error.requestOptions.method}');
    if (error.response?.data != null) {
      _log('   Response Data: ${error.response?.data}');
    }

    switch (error.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
        return ApiTimeoutException(
          message: 'The request took too long to complete. Please check your connection and try again.',
        );
      
      case DioExceptionType.connectionError:
        return ConnectionException(
          message: 'Unable to connect to the server. Please check your internet connection and try again.',
        );
      
      case DioExceptionType.badResponse:
        switch (statusCode) {
          case 400:
            return ValidationException(message: message);
          case 422:
            // Extract validation errors from FastAPI-style detail array
            String? validationMessage;
            if (responseData is Map<String, dynamic> &&
                responseData['detail'] != null) {
              final detail = responseData['detail'];
              if (detail is List && detail.isNotEmpty) {
                final msgs = <String>[];
                for (final item in detail) {
                  if (item is Map && item['msg'] is String) {
                    msgs.add(item['msg'] as String);
                  }
                }
                if (msgs.isNotEmpty) validationMessage = msgs.join('. ');
              } else if (detail is String) {
                validationMessage = detail;
              }
            }
            return ValidationException(
              message: validationMessage ?? message ?? 'Validation failed',
            );
          case 401:
            return UnauthorizedException(message: message);
          case 403:
            return ForbiddenException(message: message);
          case 404:
            return NotFoundException(message: message);
          case 409:
            return ConflictException(message: message);
          case 500:
          case 502:
          case 503:
            return ServerException(message: message);
          default:
            return ApiException(
              message: message ?? 'An error occurred',
              statusCode: statusCode,
            );
        }
      
      case DioExceptionType.cancel:
        return ApiException(
          message: 'Request was cancelled',
          statusCode: null,
        );
      
      case DioExceptionType.unknown:
      default:
        // Check if it's a connection-related error
        if (error.error != null) {
          final errorString = error.error.toString().toLowerCase();
          if (errorString.contains('socketexception') ||
              errorString.contains('connection refused') ||
              errorString.contains('network is unreachable') ||
              errorString.contains('no route to host') ||
              errorString.contains('connection failed') ||
              errorString.contains('handshake')) {
            return ConnectionException(
              message: 'Unable to connect to the server. Please check your internet connection and try again.',
            );
          }
        }
        return NetworkException(
          message: 'An unexpected error occurred. Please try again.',
        );
    }
  }
}
