import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// The HarmonyOS Flutter fork adds an enum case unavailable in upstream Flutter.
bool get isHarmonyOS => !kIsWeb && defaultTargetPlatform.name == 'ohos';

const harmonyRuntime = MethodChannel('croon/harmonyos');
