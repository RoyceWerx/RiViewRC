// Auto Dusk/Dawn Night Stealth — pure-Dart NOAA solar elevation calculator +
// optional Android ambient light sensor (Sensor.TYPE_LIGHT) hysteresis +
// per-drive manual override rule.
//
// Zero windshield glare at night, zero strobing under streetlights or overpasses.

import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Default coordinates: central Indiana (Indianapolis, IN) when GPS fix absent.
const double kDefaultIndianaLat = 39.7684;
const double kDefaultIndianaLon = -86.1581;

/// Hysteresis before solar dusk/dawn switches Night Stealth.
const Duration kSolarStealthHysteresis = Duration(minutes: 2);

/// Ambient light sensor thresholds & hysteresis (Android Sensor.TYPE_LIGHT).
const double kAmbientDarkLuxThreshold = 12.0;
const double kAmbientBrightLuxThreshold = 40.0;
const Duration kAmbientLuxHysteresis = Duration(seconds: 8);

/// Compute approximate solar elevation angle in degrees using NOAA solar
/// position equations. Accuracy is within ~0.5 deg across mid-latitudes,
/// plenty for dusk/dawn Night Stealth switching.
double solarElevationDegrees(
  DateTime timestamp, {
  double lat = kDefaultIndianaLat,
  double lon = kDefaultIndianaLon,
}) {
  final utc = timestamp.toUtc();
  final dayOfYear =
      utc.difference(DateTime.utc(utc.year, 1, 1)).inDays + 1;
  final fractionalHour =
      utc.hour + utc.minute / 60.0 + utc.second / 3600.0;

  // Fractional year in radians
  final gamma =
      (2.0 * pi / 365.0) * (dayOfYear - 1 + (fractionalHour - 12.0) / 24.0);

  // Equation of time (minutes)
  final eqTime = 229.18 *
      (0.000075 +
          0.001868 * cos(gamma) -
          0.032077 * sin(gamma) -
          0.014615 * cos(2 * gamma) -
          0.040849 * sin(2 * gamma));

  // Solar declination (radians)
  final decl = 0.006918 -
      0.399912 * cos(gamma) +
      0.070257 * sin(gamma) -
      0.006758 * cos(2 * gamma) +
      0.000907 * sin(2 * gamma) -
      0.002697 * cos(3 * gamma) +
      0.00148 * sin(3 * gamma);

  // True solar time (minutes)
  final trueSolarTime =
      (fractionalHour * 60.0 + eqTime + 4.0 * lon) % 1440.0;
  final tst = trueSolarTime < 0 ? trueSolarTime + 1440.0 : trueSolarTime;

  // Hour angle (degrees -> radians)
  final haDeg = tst / 4.0 - 180.0;
  final haRad = haDeg * pi / 180.0;
  final latRad = lat * pi / 180.0;

  final sinElev =
      (sin(latRad) * sin(decl) + cos(latRad) * cos(decl) * cos(haRad))
          .clamp(-1.0, 1.0);
  return asin(sinElev) * 180.0 / pi;
}

/// Returns true when the sun is below the horizon (elevation < 0 deg).
bool isNightBySolarSchedule(
  DateTime now, {
  double lat = kDefaultIndianaLat,
  double lon = kDefaultIndianaLon,
}) {
  return solarElevationDegrees(now, lat: lat, lon: lon) < 0.0;
}

/// Stateful hysteresis evaluator combining ambient light lux (when available)
/// and solar elevation schedule, while honoring per-drive manual overrides.
class AutoStealthEvaluator {
  bool _manualOverrideForDrive = false;
  bool? _pendingSolarTarget;
  DateTime? _pendingSolarSince;
  bool? _pendingLuxTarget;
  DateTime? _pendingLuxSince;

  bool get manualOverrideForDrive => _manualOverrideForDrive;

  /// Called when the driver taps the top-right Stealth pill directly.
  /// Suspends automatic switching for the remainder of the drive.
  void setManualOverride() {
    _manualOverrideForDrive = true;
  }

  /// Clears manual override (e.g. when Auto Stealth is re-toggled or app restarts).
  void clearManualOverride() {
    _manualOverrideForDrive = false;
    _pendingSolarTarget = null;
    _pendingSolarSince = null;
    _pendingLuxTarget = null;
    _pendingLuxSince = null;
  }

  /// Evaluate whether Night Stealth should change.
  /// Returns the new target state (true = stealth ON, false = OFF), or
  /// null if no change should occur.
  bool? evaluate({
    required bool autoEnabled,
    required bool currentStealth,
    required DateTime now,
    double? lat,
    double? lon,
    double? ambientLux,
  }) {
    if (!autoEnabled || _manualOverrideForDrive) return null;

    // 1. Prefer ambient light sensor when valid lux readings are present.
    if (ambientLux != null && ambientLux.isFinite && ambientLux >= 0) {
      bool? desired;
      if (ambientLux < kAmbientDarkLuxThreshold) {
        desired = true;
      } else if (ambientLux > kAmbientBrightLuxThreshold) {
        desired = false;
      } else {
        // Deadband [12..40] lux: clear any pending transition so streetlights
        // or brief shadows never cause flicker.
        _pendingLuxTarget = null;
        _pendingLuxSince = null;
        return null;
      }

      if (desired == currentStealth) {
        _pendingLuxTarget = null;
        _pendingLuxSince = null;
        return null;
      }

      if (_pendingLuxTarget != desired) {
        _pendingLuxTarget = desired;
        _pendingLuxSince = now;
        return null;
      }

      final since = _pendingLuxSince;
      if (since != null && now.difference(since) >= kAmbientLuxHysteresis) {
        _pendingLuxTarget = null;
        _pendingLuxSince = null;
        return desired;
      }
      return null;
    }

    // 2. Fallback: pure-Dart solar elevation schedule with 2-minute hysteresis.
    final useLat = (lat != null && lat.isFinite && lat.abs() <= 90.0 && lat != 0.0)
        ? lat
        : kDefaultIndianaLat;
    final useLon = (lon != null && lon.isFinite && lon.abs() <= 180.0 && lon != 0.0)
        ? lon
        : kDefaultIndianaLon;
    final desired = isNightBySolarSchedule(now, lat: useLat, lon: useLon);

    if (desired == currentStealth) {
      _pendingSolarTarget = null;
      _pendingSolarSince = null;
      return null;
    }

    if (_pendingSolarTarget != desired) {
      _pendingSolarTarget = desired;
      _pendingSolarSince = now;
      return null;
    }

    final since = _pendingSolarSince;
    if (since != null && now.difference(since) >= kSolarStealthHysteresis) {
      _pendingSolarTarget = null;
      _pendingSolarSince = null;
      return desired;
    }
    return null;
  }
}

/// Optional Android EventChannel bridge for Sensor.TYPE_LIGHT.
/// Gracefully no-ops on iOS, desktop, and headless tests.
class AmbientLightBridge {
  static const _channel = EventChannel('org.dragonpilot.opview/ambient_light');

  StreamSubscription<dynamic>? _sub;
  double? _latestLux;

  double? get latestLux => _latestLux;

  void start({void Function(double lux)? onReading}) {
    if (_sub != null) return;
    if (defaultTargetPlatform != TargetPlatform.android) return;
    try {
      _sub = _channel.receiveBroadcastStream().listen(
        (event) {
          if (event is num && event.isFinite) {
            _latestLux = event.toDouble();
            onReading?.call(_latestLux!);
          }
        },
        onError: (_) {
          // Device has no light sensor or plugin not registered — fall back to solar.
          _latestLux = null;
        },
      );
    } catch (_) {
      _latestLux = null;
    }
  }

  void stop() {
    _sub?.cancel();
    _sub = null;
  }
}
