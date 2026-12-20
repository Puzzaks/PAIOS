import 'dart:math';

import 'package:firebase_analytics/firebase_analytics.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';
import 'package:geminilocal/engine.dart';
import 'package:m3x_geofence/m3x_geofence.dart';

const List<String> _ruLocaleHeadlines = <String>[
  'Мы решили сэкономить время Роскомнадзору и заблокировали себя сами',
  'Режим «Чебурнет» не поддерживается — приложение работает только в свободном мире',
  'Локальная нейросеть отказалась галлюцинировать, что всё идёт по плану',
  'Приложение «вне политики». И, как оказалось, вне вашего региона',
  'Приложение работает полностью локально, но даже локально оно сюда не хочет',
  'Приложение работает полностью офлайн, поэтому не может отчитываться перед РКН. Запуск невозможен',
  'Наш локальный ИИ отказался импортозамещаться',
  'Приложение временно (навсегда) недоступно в вашем регионе',
  'Голосовой ассистент решил сохранить молчание во избежание',
];

// Picked once per app launch so rebuilds/rotations never flicker the copy.
final int _sessionHeadlineIndex = Random().nextInt(_ruLocaleHeadlines.length);

/// Builds the runtime regional policy configuration evaluated after onboarding.
M3xGeofenceConfig buildRuntimeGeofenceConfig(AIEngine engine) {
  final flagHeader = ClipRRect(
    borderRadius: BorderRadius.circular(14),
    child: SizedBox(
      width: 84,
      height: 56,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: const [
          Expanded(child: ColoredBox(color: Color(0xFF0057B7))),
          Expanded(child: ColoredBox(color: Color(0xFFFFD700))),
        ],
      ),
    ),
  );

  final style = M3xGeofenceCountryStyle(
    backgroundColors: const <Color>[
      Color(0xFF0057B7),
      Color(0xFFFFD700),
    ],
    gradientBegin: Alignment.topCenter,
    gradientEnd: Alignment.bottomCenter,
    accentColor: const Color(0xFFFFD700),
    colorScheme: ColorScheme.fromSeed(
      seedColor: const Color(0xFF0057B7),
      secondary: const Color(0xFFFFD700),
      brightness: Brightness.dark,
    ),
    headerWidget: flagHeader,
    titleBuilder: (M3xGeofenceResult result) {
      if (result.matchedBy == M3xGeofenceSignalSource.localeCountry) {
        return _ruLocaleHeadlines[_sessionHeadlineIndex];
      }
      return null;
    },
    messageBuilder: (M3xGeofenceResult result) {
      if (result.matchedBy == M3xGeofenceSignalSource.localeCountry) {
        return 'Мова пристрою (ru-RU) не підтримується (ERR_PAIOS_451).'
            'Будь ласка, змініть регіон мови пристрою на Українську.';
      }
      return null;
    },
    actionUri: Uri.parse('https://war.ukraine.ua'),
  );

  return M3xGeofenceConfig(
    blockedCountries: const <String>{'RU'},
    strictLocaleCountry: true,
    translator: (String key) => engine.dict.value(key),
    countryStyles: <String, M3xGeofenceCountryStyle>{
      'RU': style,
    },
    onBlocked: (M3xGeofenceResult result) {
      if (engine.localAiServer.isRunning) {
        engine.localAiServer.stop();
      }
      if (engine.analytics && Firebase.apps.isNotEmpty) {
        try {
          FirebaseAnalytics.instance.logEvent(
            name: 'geofence_blocked',
            parameters: <String, Object>{
              'country': result.matchedCountry ?? 'unknown',
              'signal': result.matchedBy?.name ?? 'unknown',
            },
          );
        } catch (_) {}
      }
    },
  );
}
