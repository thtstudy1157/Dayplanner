import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:table_calendar/table_calendar.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const DayPlannerApp());
}

/// Generates a random 16-byte salt and hashes the PIN with multiple rounds
/// of mixing so the raw passcode is never stored in plain text.
class PinHasher {
  static const _saltKey = 'vault_pin_salt';
  static const _hashKey = 'vault_pin_hash';

  static String _generateSalt() {
    final rng = Random.secure();
    final bytes = List<int>.generate(16, (_) => rng.nextInt(256));
    return base64UrlEncode(bytes);
  }

  static String _computeHash(String pin, String salt) {
    final input = utf8.encode('$salt::$pin::dayplanner_v2');
    var h1 = 0x811c9dc5;
    var h2 = 0x9e3779b9;
    for (var round = 0; round < 2048; round++) {
      for (final b in input) {
        h1 ^= b;
        h1 = (h1 * 0x01000193) & 0xffffffff;
        h2 ^= (b + round) & 0xff;
        h2 = ((h2 << 5) | (h2 >> 27)) & 0xffffffff;
        h2 = (h2 * 0x85ebca6b) & 0xffffffff;
      }
      h1 ^= (h2 + round) & 0xffffffff;
    }
    return '${h1.toRadixString(16).padLeft(8, '0')}'
        '${h2.toRadixString(16).padLeft(8, '0')}';
  }

  static Future<bool> hasPin() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.containsKey(_hashKey) && prefs.containsKey(_saltKey);
  }

  static Future<void> savePin(String pin) async {
    final prefs = await SharedPreferences.getInstance();
    final salt = _generateSalt();
    await prefs.setString(_saltKey, salt);
    await prefs.setString(_hashKey, _computeHash(pin, salt));
  }

  static Future<bool> verifyPin(String pin) async {
    final prefs = await SharedPreferences.getInstance();
    final salt = prefs.getString(_saltKey);
    final stored = prefs.getString(_hashKey);
    if (salt == null || stored == null) return false;
    return _computeHash(pin, salt) == stored;
  }
}

/// Top-level app shell. Defaults to the decoy Calendar.
/// Automatically locks back to Calendar when the app is backgrounded.
class DayPlannerApp extends StatefulWidget {
  const DayPlannerApp({super.key});

  @override
  State<DayPlannerApp> createState() => _DayPlannerAppState();
}

class _DayPlannerAppState extends State<DayPlannerApp>
    with WidgetsBindingObserver {
  final GlobalKey<NavigatorState> _navKey = GlobalKey<NavigatorState>();
  ThemeMode _themeMode = ThemeMode.dark;
  bool _startWeekOnSunday = false;
  bool _isVaultUnlocked = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _loadPrefs();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> _loadPrefs() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() {
      _themeMode = (prefs.getBool('dark_mode') ?? true)
          ? ThemeMode.dark
          : ThemeMode.light;
      _startWeekOnSunday = prefs.getBool('week_start_sunday') ?? false;
    });
  }

  Future<void> _toggleTheme(bool isDark) async {
    setState(() => _themeMode = isDark ? ThemeMode.dark : ThemeMode.light);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('dark_mode', isDark);
  }

  Future<void> _toggleWeekStart(bool sunday) async {
    setState(() => _startWeekOnSunday = sunday);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('week_start_sunday', sunday);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Auto-lock the hidden chat whenever the user leaves the app.
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      if (_isVaultUnlocked) {
        _isVaultUnlocked = false;
        _navKey.currentState?.popUntil((route) => route.isFirst);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      navigatorKey: _navKey,
      debugShowCheckedModeBanner: false,
      title: 'DayPlanner',
      themeMode: _themeMode,
      theme: ThemeData(
        useMaterial3: true,
        colorSchemeSeed: const Color(0xFF00A884),
        brightness: Brightness.light,
      ),
      darkTheme: ThemeData(
        useMaterial3: true,
        colorSchemeSeed: const Color(0xFF00A884),
        brightness: Brightness.dark,
        scaffoldBackgroundColor: const Color(0xFF0B141A),
      ),
      home: CalendarHomeScreen(
        isDarkMode: _themeMode == ThemeMode.dark,
        onToggleTheme: _toggleTheme,
        startWeekOnSunday: _startWeekOnSunday,
        onToggleWeekStart: _toggleWeekStart,
        onUnlockStateChanged: (unlocked) => _isVaultUnlocked = unlocked,
      ),
    );
  }
}

// ============================================================================
// DECOY LAYER: Functional Calendar + Normal Settings + Hidden 5-Tap Trigger
// ============================================================================

class CalendarEvent {
  CalendarEvent({required this.title, required this.time});
  final String title;
  final String time;

  Map<String, dynamic> toJson() => {'title': title, 'time': time};
  factory CalendarEvent.fromJson(Map<String, dynamic> json) =>
      CalendarEvent(title: json['title'] ?? '', time: json['time'] ?? '');
}

class CalendarHomeScreen extends StatefulWidget {
  const CalendarHomeScreen({
    super.key,
    required this.isDarkMode,
    required this.onToggleTheme,
    required this.startWeekOnSunday,
    required this.onToggleWeekStart,
    required this.onUnlockStateChanged,
  });

  final bool isDarkMode;
  final ValueChanged<bool> onToggleTheme;
  final bool startWeekOnSunday;
  final ValueChanged<bool> onToggleWeekStart;
  final ValueChanged<bool> onUnlockStateChanged;

  @override
  State<CalendarHomeScreen> createState() => _CalendarHomeScreenState();
}

class _CalendarHomeScreenState extends State<CalendarHomeScreen> {
  DateTime _focusedDay = DateTime.now();
  DateTime _selectedDay = DateTime.now();
  CalendarFormat _format = CalendarFormat.month;
  final Map<String, List<CalendarEvent>> _events = {};

  @override
  void initState() {
    super.initState();
    _loadEvents();
  }

  String _dayKey(DateTime d) => '${d.year}-${d.month}-${d.day}';

  Future<void> _loadEvents() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString('calendar_events');
    if (raw != null) {
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      decoded.forEach((k, v) {
        _events[k] = (v as List)
            .map((e) => CalendarEvent.fromJson(e as Map<String, dynamic>))
            .toList();
      });
    } else {
      final today = _dayKey(DateTime.now());
      _events[today] = [
        CalendarEvent(title: 'Morning Standup', time: '09:30 AM'),
        CalendarEvent(title: 'Grocery & Errands', time: '06:00 PM'),
      ];
    }
    if (mounted) setState(() {});
  }

  Future<void> _saveEvents() async {
    final prefs = await SharedPreferences.getInstance();
    final encoded = _events.map(
      (k, v) => MapEntry(k, v.map((e) => e.toJson()).toList()),
    );
    await prefs.setString('calendar_events', jsonEncode(encoded));
  }

  List<CalendarEvent> _getEventsForDay(DateTime day) =>
      _events[_dayKey(day)] ?? [];

  void _addEventDialog() {
    final titleCtrl = TextEditingController();
    final timeCtrl = TextEditingController(text: '10:00 AM');
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('New Event'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: titleCtrl,
              autofocus: true,
              decoration: const InputDecoration(labelText: 'Title'),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: timeCtrl,
              decoration: const InputDecoration(labelText: 'Time'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              final text = titleCtrl.text.trim();
              if (text.isNotEmpty) {
                final key = _dayKey(_selectedDay);
                _events.putIfAbsent(key, () => []);
                _events[key]!.add(
                  CalendarEvent(
                    title: text,
                    time: timeCtrl.text.trim().isEmpty
                        ? 'All Day'
                        : timeCtrl.text.trim(),
                  ),
                );
                _saveEvents();
                setState(() {});
              }
              Navigator.pop(ctx);
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final selectedEvents = _getEventsForDay(_selectedDay);
    return Scaffold(
      appBar: AppBar(
        title: const Text('DayPlanner'),
        actions: [
          IconButton(
            tooltip: 'Settings',
            icon: const Icon(Icons.settings_outlined),
            onPressed: () {
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => DecoySettingsScreen(
                    isDarkMode: widget.isDarkMode,
                    onToggleTheme: widget.onToggleTheme,
                    startWeekOnSunday: widget.startWeekOnSunday,
                    onToggleWeekStart: widget.onToggleWeekStart,
                    onUnlockStateChanged: widget.onUnlockStateChanged,
                  ),
                ),
              );
            },
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton(
        onPressed: _addEventDialog,
        child: const Icon(Icons.add),
      ),
      body: Column(
        children: [
          TableCalendar<CalendarEvent>(
            firstDay: DateTime.utc(2020, 1, 1),
            lastDay: DateTime.utc(2035, 12, 31),
            focusedDay: _focusedDay,
            calendarFormat: _format,
            startingDayOfWeek: widget.startWeekOnSunday
                ? StartingDayOfWeek.sunday
                : StartingDayOfWeek.monday,
            selectedDayPredicate: (day) => isSameDay(_selectedDay, day),
            eventLoader: _getEventsForDay,
            onDaySelected: (selected, focused) {
              setState(() {
                _selectedDay = selected;
                _focusedDay = focused;
              });
            },
            onFormatChanged: (fmt) => setState(() => _format = fmt),
            calendarStyle: CalendarStyle(
              todayDecoration: BoxDecoration(
                color: Theme.of(context).colorScheme.primary.withOpacity(0.35),
                shape: BoxShape.circle,
              ),
              selectedDecoration: BoxDecoration(
                color: Theme.of(context).colorScheme.primary,
                shape: BoxShape.circle,
              ),
              markerDecoration: BoxDecoration(
                color: Theme.of(context).colorScheme.tertiary,
                shape: BoxShape.circle,
              ),
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: selectedEvents.isEmpty
                ? const Center(
                    child: Text(
                      'No events scheduled for this day.',
                      style: TextStyle(color: Colors.grey),
                    ),
                  )
                : ListView.builder(
                    padding: const EdgeInsets.all(12),
                    itemCount: selectedEvents.length,
                    itemBuilder: (_, i) {
                      final ev = selectedEvents[i];
                      return Card(
                        child: ListTile(
                          leading: const Icon(Icons.event_note_outlined),
                          title: Text(ev.title),
                          subtitle: Text(ev.time),
                          trailing: IconButton(
                            icon: const Icon(Icons.delete_outline, size: 20),
                            onPressed: () {
                              setState(() => selectedEvents.removeAt(i));
                              _saveEvents();
                            },
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}

class DecoySettingsScreen extends StatefulWidget {
  const DecoySettingsScreen({
    super.key,
    required this.isDarkMode,
    required this.onToggleTheme,
    required this.startWeekOnSunday,
    required this.onToggleWeekStart,
    required this.onUnlockStateChanged,
  });

  final bool isDarkMode;
  final ValueChanged<bool> onToggleTheme;
  final bool startWeekOnSunday;
  final ValueChanged<bool> onToggleWeekStart;
  final ValueChanged<bool> onUnlockStateChanged;

  @override
  State<DecoySettingsScreen> createState() => _DecoySettingsScreenState();
}

class _DecoySettingsScreenState extends State<DecoySettingsScreen> {
  late bool _darkMode = widget.isDarkMode;
  late bool _startOnSunday = widget.startWeekOnSunday;
  int _secretTapCount = 0;
  DateTime? _lastTapTime;

  Future<void> _handleVersionTap() async {
    final now = DateTime.now();
    if (_lastTapTime == null ||
        now.difference(_lastTapTime!) > const Duration(milliseconds: 2200)) {
      _secretTapCount = 1;
    } else {
      _secretTapCount++;
    }
    _lastTapTime = now;

    if (_secretTapCount >= 5) {
      _secretTapCount = 0;
      HapticFeedback.mediumImpact();
      final hasPin = await PinHasher.hasPin();
      if (!mounted) return;
      Navigator.push(
        context,
        PageRouteBuilder(
          transitionDuration: const Duration(milliseconds: 280),
          pageBuilder: (_, __, ___) => SecretPinScreen(
            isSetupMode: !hasPin,
            onUnlockStateChanged: widget.onUnlockStateChanged,
          ),
          transitionsBuilder: (_, anim, __, child) =>
              FadeTransition(opacity: anim, child: child),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: ListView(
        children: [
          SwitchListTile(
            secondary: const Icon(Icons.dark_mode_outlined),
            title: const Text('Dark Appearance'),
            value: _darkMode,
            onChanged: (v) {
              setState(() => _darkMode = v);
              widget.onToggleTheme(v);
            },
          ),
          ListTile(
            leading: const Icon(Icons.calendar_view_week_outlined),
            title: const Text('Start Week On'),
            subtitle: Text(_startOnSunday ? 'Sunday' : 'Monday'),
            onTap: () {
              final next = !_startOnSunday;
              setState(() => _startOnSunday = next);
              widget.onToggleWeekStart(next);
            },
          ),
          const Divider(),
          ListTile(
            leading: const Icon(Icons.storage_outlined),
            title: const Text('Local Storage'),
            subtitle: const Text('Events are saved on this device'),
            onTap: () {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('All events saved locally.')),
              );
            },
          ),
          // Hidden trigger: tap "Version" 5 times rapidly.
          ListTile(
            leading: const Icon(Icons.info_outline),
            title: const Text('Version'),
            subtitle: const Text('2.4.1 (build 2410)'),
            onTap: _handleVersionTap,
          ),
        ],
      ),
    );
  }
}

// ============================================================================
// STEALTH PIN GATE (Custom PIN created on first unlock + salted hash)
// ============================================================================

class SecretPinScreen extends StatefulWidget {
  const SecretPinScreen({
    super.key,
    required this.isSetupMode,
    required this.onUnlockStateChanged,
  });

  final bool isSetupMode;
  final ValueChanged<bool> onUnlockStateChanged;

  @override
  State<SecretPinScreen> createState() => _SecretPinScreenState();
}

class _SecretPinScreenState extends State<SecretPinScreen>
    with SingleTickerProviderStateMixin {
  String _entered = '';
  String? _firstSetupPin;
  String? _helperText;
  int _attempts = 0;

  late final AnimationController _shakeCtrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 350),
  );

  @override
  void dispose() {
    _shakeCtrl.dispose();
    super.dispose();
  }

  void _openVault() {
    widget.onUnlockStateChanged(true);
    Navigator.pushReplacement(
      context,
      PageRouteBuilder(
        transitionDuration: const Duration(milliseconds: 320),
        pageBuilder: (_, __, ___) => VaultHomeScreen(
          onLock: () {
            widget.onUnlockStateChanged(false);
            Navigator.of(context).popUntil((r) => r.isFirst);
          },
        ),
        transitionsBuilder: (_, anim, __, child) {
          final slide = Tween(
            begin: const Offset(0, 0.08),
            end: Offset.zero,
          ).animate(CurvedAnimation(
            parent: anim,
            curve: Curves.easeOutCubic,
          ));
          return FadeTransition(
            opacity: anim,
            child: SlideTransition(position: slide, child: child),
          );
        },
      ),
    );
  }

  void _onDigit(String digit) {
    if (_entered.length >= 4) return;
    HapticFeedback.selectionClick();
    setState(() => _entered += digit);

    if (_entered.length == 4) {
      Future.delayed(const Duration(milliseconds: 120), () async {
        if (!mounted) return;
        if (widget.isSetupMode) {
          if (_firstSetupPin == null) {
            setState(() {
              _firstSetupPin = _entered;
              _entered = '';
              _helperText = 'Confirm your new PIN';
            });
          } else if (_entered == _firstSetupPin) {
            await PinHasher.savePin(_entered);
            if (!mounted) return;
            _openVault();
          } else {
            HapticFeedback.heavyImpact();
            _shakeCtrl.forward(from: 0);
            setState(() {
              _firstSetupPin = null;
              _entered = '';
              _helperText = 'PINs did not match — try again';
            });
          }
          return;
        }

        final ok = await PinHasher.verifyPin(_entered);
        if (!mounted) return;
        if (ok) {
          _openVault();
        } else {
          HapticFeedback.heavyImpact();
          _attempts++;
          _shakeCtrl.forward(from: 0);
          setState(() => _entered = '');
          // Silently return to Calendar after 3 wrong tries to preserve stealth.
          if (_attempts >= 3) {
            Navigator.of(context).popUntil((r) => r.isFirst);
          }
        }
      });
    }
  }

  void _onBackspace() {
    if (_entered.isEmpty) return;
    setState(() => _entered = _entered.substring(0, _entered.length - 1));
  }

  @override
  Widget build(BuildContext context) {
    final title = widget.isSetupMode
        ? (_firstSetupPin == null ? 'Create Passcode' : 'Confirm Passcode')
        : 'Enter Passcode';

    return Scaffold(
      body: SafeArea(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const Icon(Icons.lock_outline, size: 36),
            const SizedBox(height: 12),
            Text(
              title,
              style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w600),
            ),
            if (_helperText != null) ...[
              const SizedBox(height: 6),
              Text(
                _helperText!,
                style: const TextStyle(fontSize: 13, color: Colors.grey),
              ),
            ],
            const SizedBox(height: 24),
            AnimatedBuilder(
              animation: _shakeCtrl,
              builder: (_, child) {
                final offset = 12 *
                    (1 - _shakeCtrl.value) *
                    (((_shakeCtrl.value * 12).floor().isEven) ? 1 : -1);
                return Transform.translate(
                  offset: Offset(_shakeCtrl.isAnimating ? offset : 0, 0),
                  child: child,
                );
              },
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: List.generate(4, (i) {
                  final filled = i < _entered.length;
                  return AnimatedContainer(
                    duration: const Duration(milliseconds: 160),
                    margin: const EdgeInsets.symmetric(horizontal: 10),
                    width: filled ? 16 : 14,
                    height: filled ? 16 : 14,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: filled
                          ? Theme.of(context).colorScheme.primary
                          : Colors.transparent,
                      border: Border.all(
                        color: Theme.of(context).colorScheme.primary,
                        width: 2,
                      ),
                    ),
                  );
                }),
              ),
            ),
            const SizedBox(height: 36),
            SizedBox(
              width: 280,
              child: GridView.count(
                shrinkWrap: true,
                crossAxisCount: 3,
                mainAxisSpacing: 14,
                crossAxisSpacing: 14,
                children: [
                  for (final d in ['1', '2', '3', '4', '5', '6', '7', '8', '9'])
                    _PinKey(label: d, onTap: () => _onDigit(d)),
                  _PinKey(
                    icon: Icons.close,
                    onTap: () => Navigator.pop(context),
                  ),
                  _PinKey(label: '0', onTap: () => _onDigit('0')),
                  _PinKey(icon: Icons.backspace_outlined, onTap: _onBackspace),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _PinKey extends StatelessWidget {
  const _PinKey({this.label, this.icon, required this.onTap});
  final String? label;
  final IconData? icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      shape: const CircleBorder(),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onTap,
        child: Center(
          child: label != null
              ? Text(
                  label!,
                  style: const TextStyle(
                    fontSize: 24,
                    fontWeight: FontWeight.w500,
                  ),
                )
              : Icon(icon, size: 22),
        ),
      ),
    );
  }
}

// ============================================================================
// HIDDEN MESSAGING APP (WhatsApp + Telegram UX, persisted on device)
// ============================================================================

class ChatThread {
  ChatThread({
    required this.id,
    required this.name,
    required this.avatarText,
    required this.avatarColorValue,
    required this.online,
    required this.pinned,
    required this.unread,
    required this.messages,
  });

  final String id;
  final String name;
  final String avatarText;
  final int avatarColorValue;
  final bool online;
  bool pinned;
  int unread;
  final List<ChatMessage> messages;

  Color get avatarColor => Color(avatarColorValue);

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'avatarText': avatarText,
        'avatarColorValue': avatarColorValue,
        'online': online,
        'pinned': pinned,
        'unread': unread,
        'messages': messages.map((m) => m.toJson()).toList(),
      };

  factory ChatThread.fromJson(Map<String, dynamic> json) => ChatThread(
        id: json['id'] ?? '',
        name: json['name'] ?? '',
        avatarText: json['avatarText'] ?? '?',
        avatarColorValue: json['avatarColorValue'] ?? 0xFF00A884,
        online: json['online'] ?? false,
        pinned: json['pinned'] ?? false,
        unread: json['unread'] ?? 0,
        messages: ((json['messages'] as List?) ?? [])
            .map((e) => ChatMessage.fromJson(e as Map<String, dynamic>))
            .toList(),
      );
}

class ChatMessage {
  ChatMessage({
    required this.id,
    required this.text,
    required this.isMe,
    required this.time,
    this.status = 'read',
    this.replyTo,
    this.reaction,
    this.isVoiceNote = false,
    this.voiceDuration = '0:08',
  });

  final String id;
  String text;
  final bool isMe;
  final String time;
  String status; // sent | delivered | read
  String? replyTo;
  String? reaction;
  final bool isVoiceNote;
  final String voiceDuration;

  Map<String, dynamic> toJson() => {
        'id': id,
        'text': text,
        'isMe': isMe,
        'time': time,
        'status': status,
        'replyTo': replyTo,
        'reaction': reaction,
        'isVoiceNote': isVoiceNote,
        'voiceDuration': voiceDuration,
      };

  factory ChatMessage.fromJson(Map<String, dynamic> json) => ChatMessage(
        id: json['id'] ?? '',
        text: json['text'] ?? '',
        isMe: json['isMe'] ?? true,
        time: json['time'] ?? '',
        status: json['status'] ?? 'read',
        replyTo: json['replyTo'],
        reaction: json['reaction'],
        isVoiceNote: json['isVoiceNote'] ?? false,
        voiceDuration: json['voiceDuration'] ?? '0:08',
      );
}

class VaultHomeScreen extends StatefulWidget {
  const VaultHomeScreen({super.key, required this.onLock});
  final VoidCallback onLock;

  @override
  State<VaultHomeScreen> createState() => _VaultHomeScreenState();
}

class _VaultHomeScreenState extends State<VaultHomeScreen> {
  static const _threadsKey = 'vault_chat_threads_v2';
  int _tab = 0;
  String _searchQuery = '';
  List<ChatThread> _threads = [];
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    _loadThreads();
  }

  List<ChatThread> _defaultThreads() => [
        ChatThread(
          id: '1',
          name: 'Rafi',
          avatarText: 'R',
          avatarColorValue: 0xFF00A884,
          online: true,
          pinned: true,
          unread: 2,
          messages: [
            ChatMessage(
              id: 'm1',
              text: 'Hey! Did you test the hidden trigger inside Settings?',
              isMe: false,
              time: '9:14 PM',
            ),
            ChatMessage(
              id: 'm2',
              text: 'Yes — 5 taps on Version opens the PIN pad cleanly.',
              isMe: true,
              time: '9:15 PM',
              reaction: '🔥',
            ),
            ChatMessage(
              id: 'm3',
              text: '😍',
              isMe: false,
              time: '9:16 PM',
            ),
          ],
        ),
        ChatThread(
          id: '2',
          name: 'Project Crew',
          avatarText: 'P',
          avatarColorValue: 0xFF536DFE,
          online: false,
          pinned: false,
          unread: 1,
          messages: [
            ChatMessage(
              id: 'g1',
              text: 'Voice note update',
              isMe: false,
              time: '8:42 PM',
              isVoiceNote: true,
              voiceDuration: '0:14',
            ),
            ChatMessage(
              id: 'g2',
              text: 'Messages now persist locally on restart.',
              isMe: true,
              time: '8:50 PM',
            ),
          ],
        ),
        ChatThread(
          id: '3',
          name: 'Nadia',
          avatarText: 'N',
          avatarColorValue: 0xFFE91E63,
          online: true,
          pinned: false,
          unread: 0,
          messages: [
            ChatMessage(
              id: 'n1',
              text: 'See you tomorrow!',
              isMe: false,
              time: 'Yesterday',
            ),
          ],
        ),
      ];

  Future<void> _loadThreads() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_threadsKey);
    if (raw != null) {
      final decoded = jsonDecode(raw) as List<dynamic>;
      _threads = decoded
          .map((e) => ChatThread.fromJson(e as Map<String, dynamic>))
          .toList();
    } else {
      _threads = _defaultThreads();
      await _saveThreads();
    }
    if (mounted) setState(() => _loaded = true);
  }

  Future<void> _saveThreads() async {
    final prefs = await SharedPreferences.getInstance();
    final encoded = jsonEncode(_threads.map((t) => t.toJson()).toList());
    await prefs.setString(_threadsKey, encoded);
  }

  @override
  Widget build(BuildContext context) {
    if (!_loaded) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }

    final filtered = _threads
        .where((t) {
          final q = _searchQuery.toLowerCase();
          if (q.isEmpty) return true;
          final lastText =
              t.messages.isNotEmpty ? t.messages.last.text.toLowerCase() : '';
          return t.name.toLowerCase().contains(q) || lastText.contains(q);
        })
        .toList()
      ..sort((a, b) => (b.pinned ? 1 : 0) - (a.pinned ? 1 : 0));

    return Scaffold(
      appBar: AppBar(
        title: Text(_tab == 0
            ? 'Chats'
            : _tab == 1
                ? 'Updates'
                : 'Vault Settings'),
        actions: [
          IconButton(
            tooltip: 'Lock now',
            icon: const Icon(Icons.lock_outline),
            onPressed: widget.onLock,
          ),
        ],
      ),
      body: IndexedStack(
        index: _tab,
        children: [
          // Tab 0: Chats List
          Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 6),
                child: TextField(
                  onChanged: (v) => setState(() => _searchQuery = v),
                  decoration: InputDecoration(
                    hintText: 'Search chats...',
                    prefixIcon: const Icon(Icons.search),
                    isDense: true,
                    filled: true,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(24),
                      borderSide: BorderSide.none,
                    ),
                  ),
                ),
              ),
              Expanded(
                child: ListView.builder(
                  itemCount: filtered.length,
                  itemBuilder: (_, i) {
                    final chat = filtered[i];
                    final last =
                        chat.messages.isNotEmpty ? chat.messages.last : null;
                    return ListTile(
                      leading: Stack(
                        children: [
                          CircleAvatar(
                            radius: 24,
                            backgroundColor: chat.avatarColor,
                            child: Text(
                              chat.avatarText,
                              style: const TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.bold,
                                fontSize: 18,
                              ),
                            ),
                          ),
                          if (chat.online)
                            Positioned(
                              right: 0,
                              bottom: 0,
                              child: Container(
                                width: 13,
                                height: 13,
                                decoration: BoxDecoration(
                                  color: const Color(0xFF00E676),
                                  shape: BoxShape.circle,
                                  border: Border.all(
                                    color:
                                        Theme.of(context).scaffoldBackgroundColor,
                                    width: 2,
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                      title: Row(
                        children: [
                          Text(
                            chat.name,
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                          if (chat.pinned) ...[
                            const SizedBox(width: 6),
                            const Icon(Icons.push_pin,
                                size: 14, color: Colors.grey),
                          ],
                        ],
                      ),
                      subtitle: Text(
                        last == null
                            ? 'No messages yet'
                            : (last.isVoiceNote ? '🎤 Voice message' : last.text),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Text(
                            last?.time ?? '',
                            style: TextStyle(
                              fontSize: 12,
                              color: chat.unread > 0
                                  ? const Color(0xFF00A884)
                                  : Colors.grey,
                            ),
                          ),
                          const SizedBox(height: 4),
                          if (chat.unread > 0)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                                vertical: 2,
                              ),
                              decoration: const BoxDecoration(
                                color: Color(0xFF00A884),
                                shape: BoxShape.circle,
                              ),
                              child: Text(
                                '${chat.unread}',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 11,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                        ],
                      ),
                      onTap: () {
                        setState(() => chat.unread = 0);
                        _saveThreads();
                        Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (_) => ChatRoomScreen(
                              thread: chat,
                              onChanged: _saveThreads,
                            ),
                          ),
                        ).then((_) {
                          if (mounted) setState(() {});
                        });
                      },
                    );
                  },
                ),
              ),
            ],
          ),
          // Tab 1: Stories / Updates
          ListView(
            padding: const EdgeInsets.all(16),
            children: const [
              Text('Recent Updates',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15)),
              SizedBox(height: 12),
              ListTile(
                leading: CircleAvatar(
                  radius: 26,
                  backgroundColor: Color(0xFF00A884),
                  child: Text('R', style: TextStyle(color: Colors.white)),
                ),
                title: Text('Rafi'),
                subtitle: Text('18 minutes ago'),
              ),
              ListTile(
                leading: CircleAvatar(
                  radius: 26,
                  backgroundColor: Color(0xFFE91E63),
                  child: Text('N', style: TextStyle(color: Colors.white)),
                ),
                title: Text('Nadia'),
                subtitle: Text('Today, 4:10 PM'),
              ),
            ],
          ),
          // Tab 2: Vault Settings
          ListView(
            children: [
              ListTile(
                leading: const Icon(Icons.pin_outlined),
                title: const Text('Change Secret PIN'),
                subtitle: const Text('Stored with a random salt & hash'),
                onTap: () => _showChangePinDialog(context),
              ),
              const ListTile(
                leading: Icon(Icons.security_outlined),
                title: Text('Screenshot Protection'),
                subtitle: Text('FLAG_SECURE injected on Android build'),
              ),
              const ListTile(
                leading: Icon(Icons.cloud_outlined),
                title: Text('Live Backend Mode'),
                subtitle: Text(
                    'Local persistent mode — see FIREBASE_SETUP.md to sync 2 phones'),
              ),
              ListTile(
                leading: const Icon(Icons.exit_to_app),
                title: const Text('Return to Calendar'),
                onTap: widget.onLock,
              ),
            ],
          ),
        ],
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tab,
        onDestinationSelected: (i) => setState(() => _tab = i),
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.chat_bubble_outline),
            selectedIcon: Icon(Icons.chat_bubble),
            label: 'Chats',
          ),
          NavigationDestination(
            icon: Icon(Icons.donut_large_outlined),
            selectedIcon: Icon(Icons.donut_large),
            label: 'Updates',
          ),
          NavigationDestination(
            icon: Icon(Icons.shield_outlined),
            selectedIcon: Icon(Icons.shield),
            label: 'Vault',
          ),
        ],
      ),
    );
  }

  void _showChangePinDialog(BuildContext context) {
    final ctrl = TextEditingController();
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Set New 4-Digit PIN'),
        content: TextField(
          controller: ctrl,
          keyboardType: TextInputType.number,
          maxLength: 4,
          obscureText: true,
          decoration: const InputDecoration(hintText: '4 digits'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () async {
              if (RegExp(r'^\d{4}$').hasMatch(ctrl.text)) {
                await PinHasher.savePin(ctrl.text);
                if (!ctx.mounted) return;
                Navigator.pop(ctx);
                if (!context.mounted) return;
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('PIN updated securely.')),
                );
              }
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );
  }
}

// ============================================================================
// CHAT ROOM: Animated Emojis, Swipe-to-Reply, Reactions, Voice Notes
// ============================================================================

class ChatRoomScreen extends StatefulWidget {
  const ChatRoomScreen({
    super.key,
    required this.thread,
    required this.onChanged,
  });

  final ChatThread thread;
  final Future<void> Function() onChanged;

  @override
  State<ChatRoomScreen> createState() => _ChatRoomScreenState();
}

class _ChatRoomScreenState extends State<ChatRoomScreen> {
  final TextEditingController _inputCtrl = TextEditingController();
  final ScrollController _scrollCtrl = ScrollController();
  String? _replyText;
  bool _showEmojiPanel = false;
  bool _isTyping = false;

  static const _animatedEmojis = [
    '😂', '❤️', '🔥', '😍', '🎉', '🚀', '😎', '👏', '🤯', '💯', '🥳', '✨',
    '😭', '🙏', '🤝', '🫡', '⚡', '💫',
  ];

  bool _isSingleEmoji(String text) => _animatedEmojis.contains(text.trim());

  void _sendMessage([String? overrideText]) {
    final text = (overrideText ?? _inputCtrl.text).trim();
    if (text.isEmpty) return;

    final now = TimeOfDay.now().format(context);
    final newMsg = ChatMessage(
      id: DateTime.now().microsecondsSinceEpoch.toString(),
      text: text,
      isMe: true,
      time: now,
      status: 'sent',
      replyTo: _replyText,
    );
    setState(() {
      widget.thread.messages.add(newMsg);
      _inputCtrl.clear();
      _replyText = null;
      _isTyping = true;
    });
    widget.onChanged();
    _scrollToBottom();

    Future.delayed(const Duration(milliseconds: 700), () {
      if (!mounted) return;
      setState(() => newMsg.status = 'read');
      widget.onChanged();
    });
    Future.delayed(const Duration(milliseconds: 1400), () {
      if (!mounted) return;
      setState(() => _isTyping = false);
    });
  }

  void _sendVoiceNote() {
    HapticFeedback.mediumImpact();
    final now = TimeOfDay.now().format(context);
    setState(() {
      widget.thread.messages.add(
        ChatMessage(
          id: DateTime.now().microsecondsSinceEpoch.toString(),
          text: 'Voice note',
          isMe: true,
          time: now,
          isVoiceNote: true,
          voiceDuration: '0:07',
        ),
      );
    });
    widget.onChanged();
    _scrollToBottom();
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollCtrl.hasClients) {
        _scrollCtrl.animateTo(
          _scrollCtrl.position.maxScrollExtent + 120,
          duration: const Duration(milliseconds: 280),
          curve: Curves.easeOutCubic,
        );
      }
    });
  }

  void _showReactionSheet(ChatMessage msg) {
    HapticFeedback.lightImpact();
    showDialog(
      context: context,
      barrierColor: Colors.black54,
      builder: (ctx) => BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 6, sigmaY: 6),
        child: Center(
          child: Material(
            color: Colors.transparent,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.surfaceContainerHigh,
                    borderRadius: BorderRadius.circular(32),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: ['❤️', '😂', '😮', '😢', '🔥', '👍'].map((e) {
                      return InkWell(
                        borderRadius: BorderRadius.circular(20),
                        onTap: () {
                          setState(() => msg.reaction = e);
                          widget.onChanged();
                          Navigator.pop(ctx);
                        },
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 4,
                          ),
                          child: Text(e, style: const TextStyle(fontSize: 26)),
                        ),
                      );
                    }).toList(),
                  ),
                ),
                const SizedBox(height: 12),
                Card(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      ListTile(
                        leading: const Icon(Icons.reply),
                        title: const Text('Reply'),
                        onTap: () {
                          setState(() => _replyText = msg.text);
                          Navigator.pop(ctx);
                        },
                      ),
                      ListTile(
                        leading: const Icon(Icons.copy),
                        title: const Text('Copy'),
                        onTap: () {
                          Clipboard.setData(ClipboardData(text: msg.text));
                          Navigator.pop(ctx);
                        },
                      ),
                      ListTile(
                        leading: const Icon(Icons.delete_outline,
                            color: Colors.redAccent),
                        title: const Text('Delete'),
                        onTap: () {
                          setState(() => widget.thread.messages.remove(msg));
                          widget.onChanged();
                          Navigator.pop(ctx);
                        },
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 0,
        title: Row(
          children: [
            CircleAvatar(
              radius: 18,
              backgroundColor: widget.thread.avatarColor,
              child: Text(
                widget.thread.avatarText,
                style: const TextStyle(color: Colors.white),
              ),
            ),
            const SizedBox(width: 10),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(widget.thread.name, style: const TextStyle(fontSize: 16)),
                Text(
                  _isTyping
                      ? 'typing...'
                      : (widget.thread.online ? 'online' : 'last seen recently'),
                  style: TextStyle(
                    fontSize: 12,
                    color: _isTyping || widget.thread.online
                        ? const Color(0xFF00E676)
                        : Colors.grey,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
      body: Column(
        children: [
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            color: isDark ? const Color(0xFF182229) : const Color(0xFFE7F5F1),
            child: const Row(
              children: [
                Icon(Icons.push_pin, size: 15, color: Color(0xFF00A884)),
                SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Pinned: Auto-locks back to Calendar when minimized',
                    style: TextStyle(fontSize: 12),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: ListView.builder(
              controller: _scrollCtrl,
              padding: const EdgeInsets.all(12),
              itemCount: widget.thread.messages.length,
              itemBuilder: (_, i) {
                final msg = widget.thread.messages[i];
                final bigEmoji = !msg.isVoiceNote && _isSingleEmoji(msg.text);
                return Dismissible(
                  key: ValueKey(msg.id),
                  direction: DismissDirection.startToEnd,
                  confirmDismiss: (_) async {
                    HapticFeedback.selectionClick();
                    setState(() => _replyText = msg.text);
                    return false;
                  },
                  background: const Align(
                    alignment: Alignment.centerLeft,
                    child: Padding(
                      padding: EdgeInsets.only(left: 16),
                      child: Icon(Icons.reply),
                    ),
                  ),
                  child: GestureDetector(
                    onLongPress: () => _showReactionSheet(msg),
                    child: Align(
                      alignment: msg.isMe
                          ? Alignment.centerRight
                          : Alignment.centerLeft,
                      child: TweenAnimationBuilder<double>(
                        tween: Tween(begin: 0.9, end: 1.0),
                        duration: const Duration(milliseconds: 220),
                        curve: Curves.easeOutBack,
                        builder: (_, scale, child) => Transform.scale(
                          scale: scale,
                          child: child,
                        ),
                        child: Column(
                          crossAxisAlignment: msg.isMe
                              ? CrossAxisAlignment.end
                              : CrossAxisAlignment.start,
                          children: [
                            if (bigEmoji)
                              _AnimatedBigEmoji(emoji: msg.text)
                            else
                              Container(
                                margin: const EdgeInsets.symmetric(vertical: 4),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 8,
                                ),
                                constraints: BoxConstraints(
                                  maxWidth:
                                      MediaQuery.of(context).size.width * 0.76,
                                ),
                                decoration: BoxDecoration(
                                  color: msg.isMe
                                      ? (isDark
                                          ? const Color(0xFF005C4B)
                                          : const Color(0xFFD9FDD3))
                                      : (isDark
                                          ? const Color(0xFF202C33)
                                          : Colors.white),
                                  borderRadius: BorderRadius.circular(16),
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    if (msg.replyTo != null)
                                      Container(
                                        margin:
                                            const EdgeInsets.only(bottom: 6),
                                        padding: const EdgeInsets.all(6),
                                        decoration: BoxDecoration(
                                          color: Colors.black12,
                                          borderRadius:
                                              BorderRadius.circular(8),
                                          border: const Border(
                                            left: BorderSide(
                                              color: Color(0xFF00A884),
                                              width: 3,
                                            ),
                                          ),
                                        ),
                                        child: Text(
                                          msg.replyTo!,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(fontSize: 12),
                                        ),
                                      ),
                                    if (msg.isVoiceNote)
                                      Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          const Icon(Icons.play_arrow_rounded,
                                              size: 28),
                                          const SizedBox(width: 4),
                                          ...List.generate(
                                            10,
                                            (b) => Container(
                                              margin:
                                                  const EdgeInsets.symmetric(
                                                      horizontal: 1.5),
                                              width: 3,
                                              height:
                                                  (8 + (b % 4) * 5).toDouble(),
                                              decoration: BoxDecoration(
                                                color: const Color(0xFF00A884),
                                                borderRadius:
                                                    BorderRadius.circular(2),
                                              ),
                                            ),
                                          ),
                                          const SizedBox(width: 8),
                                          Text(msg.voiceDuration,
                                              style: const TextStyle(
                                                  fontSize: 12)),
                                        ],
                                      )
                                    else
                                      Text(msg.text,
                                          style:
                                              const TextStyle(fontSize: 15.5)),
                                    const SizedBox(height: 3),
                                    Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Text(
                                          msg.time,
                                          style: TextStyle(
                                            fontSize: 11,
                                            color: isDark
                                                ? Colors.white60
                                                : Colors.black54,
                                          ),
                                        ),
                                        if (msg.isMe) ...[
                                          const SizedBox(width: 4),
                                          Icon(
                                            msg.status == 'sent'
                                                ? Icons.check
                                                : Icons.done_all,
                                            size: 15,
                                            color: msg.status == 'read'
                                                ? const Color(0xFF53BDEB)
                                                : Colors.grey,
                                          ),
                                        ],
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                            if (msg.reaction != null)
                              Container(
                                margin: const EdgeInsets.only(bottom: 4),
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 6, vertical: 2),
                                decoration: BoxDecoration(
                                  color: Theme.of(context)
                                      .colorScheme
                                      .surfaceContainerHigh,
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                child: Text(msg.reaction!,
                                    style: const TextStyle(fontSize: 14)),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
          if (_replyText != null)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              color: isDark ? const Color(0xFF1F2C34) : Colors.grey.shade200,
              child: Row(
                children: [
                  const Icon(Icons.reply, size: 18, color: Color(0xFF00A884)),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _replyText!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close, size: 18),
                    onPressed: () => setState(() => _replyText = null),
                  ),
                ],
              ),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 6, 8, 8),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _inputCtrl,
                    onChanged: (_) => setState(() {}),
                    onTap: () => setState(() => _showEmojiPanel = false),
                    decoration: InputDecoration(
                      hintText: 'Message',
                      isDense: true,
                      filled: true,
                      prefixIcon: IconButton(
                        icon: Icon(_showEmojiPanel
                            ? Icons.keyboard
                            : Icons.emoji_emotions_outlined),
                        onPressed: () {
                          FocusScope.of(context).unfocus();
                          setState(() => _showEmojiPanel = !_showEmojiPanel);
                        },
                      ),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(28),
                        borderSide: BorderSide.none,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                CircleAvatar(
                  backgroundColor: const Color(0xFF00A884),
                  child: IconButton(
                    color: Colors.white,
                    icon: Icon(
                      _inputCtrl.text.trim().isEmpty ? Icons.mic : Icons.send,
                    ),
                    onPressed: _inputCtrl.text.trim().isEmpty
                        ? _sendVoiceNote
                        : _sendMessage,
                  ),
                ),
              ],
            ),
          ),
          if (_showEmojiPanel)
            SizedBox(
              height: 210,
              child: GridView.builder(
                padding: const EdgeInsets.all(10),
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 6,
                  mainAxisSpacing: 8,
                  crossAxisSpacing: 8,
                ),
                itemCount: _animatedEmojis.length,
                itemBuilder: (_, i) {
                  final emoji = _animatedEmojis[i];
                  return InkWell(
                    borderRadius: BorderRadius.circular(12),
                    onTap: () => _sendMessage(emoji),
                    child: Center(
                      child: Text(emoji, style: const TextStyle(fontSize: 30)),
                    ),
                  );
                },
              ),
            ),
        ],
      ),
    );
  }
}

/// Renders single-emoji messages with a smooth looping bounce/pulse animation.
class _AnimatedBigEmoji extends StatefulWidget {
  const _AnimatedBigEmoji({required this.emoji});
  final String emoji;

  @override
  State<_AnimatedBigEmoji> createState() => _AnimatedBigEmojiState();
}

class _AnimatedBigEmojiState extends State<_AnimatedBigEmoji>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  )..repeat(reverse: true);

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ScaleTransition(
      scale: Tween(begin: 0.94, end: 1.12).animate(
        CurvedAnimation(parent: _ctrl, curve: Curves.easeInOut),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
        child: Text(widget.emoji, style: const TextStyle(fontSize: 54)),
      ),
    );
  }
}
