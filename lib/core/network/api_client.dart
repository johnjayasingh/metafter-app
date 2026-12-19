import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import 'api_endpoints.dart';
import 'api_exceptions.dart';
import '../auth/otp_auth_service.dart';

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
  final OtpAuthService _auth = OtpAuthService.instance;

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
    try {
      final token = await _auth.accessToken();
      if (token != null) options.headers['Authorization'] = 'Bearer $token';
    } on ApiException catch (e) {
      // Could not refresh just now (offline, server down): not signed out.
      return handler.reject(DioException(
        requestOptions: options,
        type: DioExceptionType.connectionError,
        message: e.message,
      ));
    }

    _log('🚀 ${options.method} ${options.uri}');
    _log('🔑 HEADERS: ${_redactedHeaders(options.headers)}');
    return handler.next(options);
  }

  // Bodies are never logged: they carry key bundles, sealed envelopes, face
  // photos and TURN credentials.
  void _onResponse(
    Response response,
    ResponseInterceptorHandler handler,
  ) {
    _log('✅ ${response.statusCode} ${response.requestOptions.path}');
    return handler.next(response);
  }

  Future<void> _onError(
    DioException error,
    ErrorInterceptorHandler handler,
  ) async {
    final request = error.requestOptions;
    _log('❌ ${error.response?.statusCode ?? error.type} ${request.path}');

    // The server refused the access token (signing key replaced, clock off):
    // refresh once and repeat. Ending the session is OtpAuthService's call;
    // a 401 here never signs anyone out by itself.
    if (error.response?.statusCode == 401 && request.extra['retried'] != true) {
      try {
        final token = await _auth.accessToken(forceRefresh: true);
        if (token != null) {
          request.extra['retried'] = true;
          return handler.resolve(await _dio.fetch(request));
        }
      } on DioException catch (e) {
        return handler.next(e);
      } on ApiException catch (_) {
        // Could not refresh just now; report the original failure.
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
      throw apiExceptionFrom(e);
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
      throw apiExceptionFrom(e);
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
      throw apiExceptionFrom(e);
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
      throw apiExceptionFrom(e);
    }
  }
}

/// Converts a Dio failure into the app's own exception, carrying the server's
/// error code and details when it sent any.
ApiException apiExceptionFrom(DioException error) {
  final body = error.response?.data;
  final serverError = body is Map ? body['error'] : null;
  final details = serverError is Map ? serverError['details'] : null;
  return _typedException(error)
    ..code = serverError is Map ? serverError['code'] as String? : null
    ..details = details is Map ? details.cast<String, dynamic>() : const {};
}

ApiException _typedException(DioException error) {
  final statusCode = error.response?.statusCode;
  final responseData = error.response?.data;
  final serverError = responseData is Map ? responseData['error'] : null;
  final message =
      serverError is Map ? serverError['message'] as String? : null;

  // Print detailed error information
  _log('🔍 HANDLING ERROR:');
  _log('   Status Code: $statusCode');
  _log('   Message: $message');
  _log('   Error Type: ${error.type}');
  _log('   Path: ${error.requestOptions.path}');
  _log('   Method: ${error.requestOptions.method}');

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
