import 'dart:async';
import 'dart:convert';

import 'package:geminilocal/services/internal_tools/internal_tool_formatter.dart';
import 'package:geminilocal/services/internal_tools/internal_tool_registry.dart';

/// Executes Open-Meteo geocoding and current + 2-day weather forecast lookups.
class WeatherTool {
  final InternalHttpGetFn _httpGet;
  final OnlineCheckFn _checkOnline;

  WeatherTool({
    required InternalHttpGetFn httpGet,
    required OnlineCheckFn checkOnline,
  })  : _httpGet = httpGet,
        _checkOnline = checkOnline;

  /// Maps a WMO weather interpretation code to a concise readable condition.
  static String describeWmoWeatherCode(int? code) {
    if (code == null) return 'Unknown';
    switch (code) {
      case 0:
        return 'Clear';
      case 1:
        return 'Mainly clear';
      case 2:
        return 'Partly cloudy';
      case 3:
        return 'Cloudy';
      case 45:
      case 48:
        return 'Fog';
      case 51:
      case 53:
      case 55:
        return 'Drizzle';
      case 56:
      case 57:
        return 'Freezing drizzle';
      case 61:
      case 63:
      case 65:
        return 'Rain';
      case 66:
      case 67:
        return 'Freezing rain';
      case 71:
      case 73:
      case 75:
      case 77:
        return 'Snow';
      case 80:
      case 81:
      case 82:
        return 'Rain showers';
      case 85:
      case 86:
        return 'Snow showers';
      case 95:
        return 'Thunderstorm';
      case 96:
      case 99:
        return 'Thunderstorm with hail';
      default:
        return 'Unknown';
    }
  }

  /// Geocodes [location] and fetches current conditions + 2-day forecast via Open-Meteo.
  Future<Map<String, dynamic>> weatherForecast(String location) async {
    final trimmedLocation = location.trim();
    if (trimmedLocation.isEmpty) {
      return {
        'found': false,
        'error': 'invalid_arguments',
        'message': 'Location must not be empty.',
      };
    }
    if (!await _checkOnline()) {
      return InternalToolFormatter.offlineErrorMap();
    }

    try {
      final geoUri = Uri.https(
        'geocoding-api.open-meteo.com',
        '/v1/search',
        {
          'name': trimmedLocation,
          'count': '1',
          'language': 'en',
          'format': 'json',
        },
      );
      final geoRes = await _httpGet(geoUri);
      if (geoRes.statusCode != 200) {
        return {
          'found': false,
          'error': 'http_${geoRes.statusCode}',
          'message':
              'Open-Meteo geocoding failed with status ${geoRes.statusCode}.',
        };
      }

      final geoJson = jsonDecode(geoRes.body);
      final results = geoJson is Map ? geoJson['results'] : null;
      if (results is! List || results.isEmpty || results.first is! Map) {
        return {
          'found': false,
          'location': trimmedLocation,
          'message': 'Location "$trimmedLocation" not found.',
        };
      }

      final place = results.first as Map;
      final lat = place['latitude'];
      final lon = place['longitude'];
      if (lat == null || lon == null) {
        return {
          'found': false,
          'location': trimmedLocation,
          'message': 'Missing coordinates for "$trimmedLocation".',
        };
      }

      final forecastUri = Uri.https(
        'api.open-meteo.com',
        '/v1/forecast',
        {
          'latitude': '$lat',
          'longitude': '$lon',
          'current':
              'temperature_2m,apparent_temperature,weather_code,wind_speed_10m,relative_humidity_2m',
          'daily':
              'temperature_2m_max,temperature_2m_min,precipitation_probability_max',
          'forecast_days': '2',
          'timezone': 'auto',
        },
      );
      final forecastRes = await _httpGet(forecastUri);
      if (forecastRes.statusCode != 200) {
        return {
          'found': false,
          'error': 'http_${forecastRes.statusCode}',
          'message':
              'Open-Meteo forecast failed with status ${forecastRes.statusCode}.',
        };
      }

      final forecastJson = jsonDecode(forecastRes.body);
      if (forecastJson is! Map<String, dynamic>) {
        return {
          'found': false,
          'error': 'invalid_response',
          'message': 'Unexpected Open-Meteo response format.',
        };
      }

      final current = forecastJson['current'] is Map
          ? forecastJson['current'] as Map
          : const {};
      final weatherCode = (current['weather_code'] as num?)?.toInt();

      final daily = forecastJson['daily'] is Map
          ? forecastJson['daily'] as Map
          : const {};
      final dates = daily['time'] is List ? daily['time'] as List : const [];
      final maxTemps = daily['temperature_2m_max'] is List
          ? daily['temperature_2m_max'] as List
          : const [];
      final minTemps = daily['temperature_2m_min'] is List
          ? daily['temperature_2m_min'] as List
          : const [];
      final precipProbs = daily['precipitation_probability_max'] is List
          ? daily['precipitation_probability_max'] as List
          : const [];

      final dailyForecast = <Map<String, dynamic>>[];
      for (var i = 0; i < dates.length && i < 2; i++) {
        dailyForecast.add({
          'date': dates[i]?.toString(),
          if (i < maxTemps.length) 'temp_max_c': maxTemps[i],
          if (i < minTemps.length) 'temp_min_c': minTemps[i],
          if (i < precipProbs.length)
            'precipitation_probability_percent': precipProbs[i],
        });
      }

      final placeName = place['name']?.toString() ?? trimmedLocation;
      final admin1 = place['admin1']?.toString();
      final country = place['country']?.toString();

      return {
        'found': true,
        'location': {
          'name': placeName,
          if (admin1 != null && admin1.isNotEmpty) 'region': admin1,
          if (country != null && country.isNotEmpty) 'country': country,
        },
        'current': {
          'temperature_c': current['temperature_2m'],
          'apparent_temperature_c': current['apparent_temperature'],
          'condition': describeWmoWeatherCode(weatherCode),
          if (weatherCode != null) 'weather_code': weatherCode,
          'wind_speed_kmh': current['wind_speed_10m'],
          'humidity_percent': current['relative_humidity_2m'],
        },
        if (dailyForecast.isNotEmpty) 'daily': dailyForecast,
      };
    } on TimeoutException {
      return {
        'found': false,
        'error': 'timeout',
        'message': 'Open-Meteo weather request timed out.',
      };
    } catch (e) {
      return {
        'found': false,
        'error': 'request_failed',
        'message': 'Weather lookup failed: $e',
      };
    }
  }
}
