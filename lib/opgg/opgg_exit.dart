// OPGG Paket 30d: the emergency exit to OpenStrap's old interface. Delta is
// always on; Einstellungen → Debug can switch to the old interface after a
// question, and only until the app is closed — the next start is Delta again.
// lib/app.dart and the splash listen to [opggUiOn].

import 'package:flutter/foundation.dart';

/// True while Delta's interface is shown. Not saved: every start begins true.
final ValueNotifier<bool> opggUiOn = ValueNotifier<bool>(true);
