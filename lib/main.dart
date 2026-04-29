import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:audioplayers/audioplayers.dart';
import 'package:file_picker/file_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'dart:convert';
import 'dart:io';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setPreferredOrientations([
    DeviceOrientation.portraitUp,
    DeviceOrientation.portraitDown,
  ]);
  runApp(const DJSamplerApp());
}

// ─────────────────────────────────────────────
// Data model for a single sample pad
// ─────────────────────────────────────────────
class SamplePad {
  String name;
  String? filePath;
  Color color;

  SamplePad({
    required this.name,
    this.filePath,
    required this.color,
  });

  Map<String, dynamic> toJson() => {
        'name': name,
        'filePath': filePath,
        'colorValue': color.value,
      };

  factory SamplePad.fromJson(Map<String, dynamic> json) => SamplePad(
        name: json['name'] as String,
        filePath: json['filePath'] as String?,
        color: Color(json['colorValue'] as int),
      );
}

// ─────────────────────────────────────────────
// Root App Widget
// ─────────────────────────────────────────────
class DJSamplerApp extends StatelessWidget {
  const DJSamplerApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Samplers',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        brightness: Brightness.dark,
        scaffoldBackgroundColor: const Color(0xFF111114),
        colorScheme: ColorScheme.dark(
          primary: const Color(0xFF00E5FF),
          surface: const Color(0xFF1C1C21),
        ),
        fontFamily: 'monospace',
      ),
      home: const SamplerHomePage(),
    );
  }
}

// ─────────────────────────────────────────────
// Home Page
// ─────────────────────────────────────────────
class SamplerHomePage extends StatefulWidget {
  const SamplerHomePage({super.key});

  @override
  State<SamplerHomePage> createState() => _SamplerHomePageState();
}

// ─────────────────────────────────────────────
// Playback state for each pad
// ─────────────────────────────────────────────
enum PadPlayState { stopped, playing, paused }

class _SamplerHomePageState extends State<SamplerHomePage> {
  // Per-pad AudioPlayer map — each pad gets its own player for instant switching
  final Map<int, AudioPlayer> _players = {};

  // Per-pad playback state: stopped / playing / paused
  final Map<int, PadPlayState> _padStates = {};

  // Grid column count toggle: 3 (default) or 4
  int _columnCount = 3;

  // True while the background load is still in progress
  bool _isLoading = false;

  // True when the user is in drag-to-reorder mode
  bool _isMoveMode = false;

  // Pad accent colours — cycling palette
  final List<Color> _padColors = const [
    Color(0xFF00E5FF), // cyan
    Color(0xFF7B61FF), // violet
    Color(0xFFFF6B6B), // coral
    Color(0xFF00C896), // emerald
    Color(0xFFFFB347), // amber
    Color(0xFFFF61DC), // pink
    Color(0xFF61FFCA), // mint
    Color(0xFFFFE761), // yellow
  ];

  // Pad list — starts empty, filled progressively
  final List<SamplePad> _pads = [];

  @override
  void initState() {
    super.initState();
    // Schedule the background load AFTER the first frame has been drawn.
    // This guarantees the UI shell is visible before any I/O begins.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _loadPadsProgressively();
    });
  }

  // ── Persistence ─────────────────────────────
  static const _prefsKey = 'sampler_pads';

  Future<void> _savePads() async {
    final prefs = await SharedPreferences.getInstance();
    final encoded = jsonEncode(_pads.map((p) => p.toJson()).toList());
    await prefs.setString(_prefsKey, encoded);
  }

  /// Reads SharedPreferences once (one I/O hit) and then drip-feeds
  /// each decoded pad into the list one-by-one so the grid grows
  /// progressively rather than appearing all at once after a delay.
  Future<void> _loadPadsProgressively() async {
    // Mark loading so the UI can show a subtle indicator if desired
    if (mounted) setState(() => _isLoading = true);

    try {
      // Single I/O call — happens off the first frame
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_prefsKey);

      if (raw == null) {
        if (mounted) setState(() => _isLoading = false);
        return;
      }

      // Decode the JSON (CPU work, but tiny for typical pad counts)
      final List decoded;
      try {
        decoded = jsonDecode(raw) as List;
      } catch (_) {
        // Corrupt data — wipe and start fresh
        await prefs.remove(_prefsKey);
        if (mounted) setState(() => _isLoading = false);
        return;
      }

      // Drip-feed each pad into the live list so the grid grows
      // one tile at a time — user sees progress immediately.
      for (final item in decoded) {
        if (!mounted) break;
        final pad = SamplePad.fromJson(item as Map<String, dynamic>);
        setState(() => _pads.add(pad));
        // Tiny yield so Flutter can paint the new tile before processing
        // the next one. Keeps the UI thread free between each pad.
        await Future.delayed(const Duration(milliseconds: 16));
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  // ── Get or create an AudioPlayer for a pad index ──
  AudioPlayer _playerFor(int index) {
    if (!_players.containsKey(index)) {
      final player = AudioPlayer();
      // ── Volume & mode ─────────────────────────
      // lowLatency = SoundPool on Android (minimal lag, full volume)
      // setVolume(1.0) = explicit max — some devices default below 1.0
      player.setPlayerMode(PlayerMode.lowLatency);
      player.setVolume(1.0);
      player.setReleaseMode(ReleaseMode.stop);
      // When playback finishes naturally → mark as stopped
      player.onPlayerComplete.listen((_) {
        if (mounted) {
          setState(() => _padStates[index] = PadPlayState.stopped);
        }
      });
      _players[index] = player;
    }
    return _players[index]!;
  }

  @override
  void dispose() {
    for (final p in _players.values) {
      p.dispose();
    }
    super.dispose();
  }

  // ── Toggle playback logic ────────────────────
  // 1st tap  → play from start
  // 2nd tap  → pause
  // 3rd tap  → resume (play from beginning)
  // Different pad → stop current, play new
  Future<void> _handlePadTap(int index) async {
    final pad = _pads[index];
    if (pad.filePath == null) return;

    // Verify file exists
    if (!await File(pad.filePath!).exists()) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Audio file not found. Please reassign.'),
            backgroundColor: Colors.redAccent,
          ),
        );
      }
      return;
    }

    final currentState = _padStates[index] ?? PadPlayState.stopped;

    // ── If a DIFFERENT pad is playing / paused → stop it first ──
    for (final entry in Map<int, PadPlayState>.from(_padStates).entries) {
      if (entry.key != index && entry.value != PadPlayState.stopped) {
        await _players[entry.key]?.stop();
        if (mounted) setState(() => _padStates[entry.key] = PadPlayState.stopped);
      }
    }

    final player = _playerFor(index);

    switch (currentState) {
      case PadPlayState.stopped:
        // 1st tap — play from beginning
        await player.play(DeviceFileSource(pad.filePath!));
        if (mounted) setState(() => _padStates[index] = PadPlayState.playing);
        break;

      case PadPlayState.playing:
        // 2nd tap — pause
        await player.pause();
        if (mounted) setState(() => _padStates[index] = PadPlayState.paused);
        break;

      case PadPlayState.paused:
        // 3rd tap — restart from beginning
        await player.stop();
        await player.play(DeviceFileSource(pad.filePath!));
        if (mounted) setState(() => _padStates[index] = PadPlayState.playing);
        break;
    }
  }

  // ── Add sample via file picker ──────────────
  Future<void> _addSample() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowMultiple: true,                  // ← multi-select enabled
      allowedExtensions: [
        'mp3', 'wav', 'pcm', 'cda', 'ogg',
        'wma', 'aac', 'flac', 'mp4', 'm4a',
      ],
    );

    if (result == null || result.files.isEmpty) return;

    // Add all selected files as pads in a single setState
    setState(() {
      for (final file in result.files) {
        if (file.path == null) continue;
        final name = file.name.replaceAll(RegExp(r'\.[^.]+$'), '');
        _pads.add(SamplePad(
          name: name,
          filePath: file.path,
          color: _padColors[_pads.length % _padColors.length],
        ));
      }
    });

    await _savePads();
  }

  // ── Replace audio for existing pad ──────────
  Future<void> _replaceAudio(int index) async {
    FilePickerResult? result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: [
        'mp3', 'wav', 'pcm', 'cda', 'ogg',
        'wma', 'aac', 'flac', 'mp4', 'm4a',
      ],
    );

    if (result != null && result.files.single.path != null) {
      final newPath = result.files.single.path!;
      final newName = result.files.single.name
          .replaceAll(RegExp(r'\.[^.]+$'), ''); // strip extension
      setState(() {
        _pads[index].filePath = newPath;
        _pads[index].name = newName; // sync pad name to new file name
      });
      await _savePads();
      if (!mounted) return;
      Navigator.pop(context);
    }
  }

  // ── Rename dialog ────────────────────────────
  void _showPadOptions(int index) {
    final pad = _pads[index];
    final controller = TextEditingController(text: pad.name);

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1E1E26),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Text(
          'Edit Pad',
          style: TextStyle(
            color: pad.color,
            fontWeight: FontWeight.bold,
            letterSpacing: 1.5,
          ),
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Rename field
            TextField(
              controller: controller,
              style: const TextStyle(color: Colors.white),
              decoration: InputDecoration(
                labelText: 'Pad Name',
                labelStyle: TextStyle(color: pad.color.withOpacity(0.7)),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(color: pad.color.withOpacity(0.3)),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(color: pad.color),
                ),
              ),
            ),
            const SizedBox(height: 16),
            // Replace audio button
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: () => _replaceAudio(index),
                icon: Icon(Icons.audio_file, color: pad.color),
                label: Text(
                  pad.filePath != null ? 'Replace Audio' : 'Assign Audio',
                  style: TextStyle(color: pad.color),
                ),
                style: OutlinedButton.styleFrom(
                  side: BorderSide(color: pad.color.withOpacity(0.5)),
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: TextButton.icon(
                onPressed: () async {
                  // Stop and dispose this pad's player
                  final player = _players.remove(index);
                  await player?.stop();
                  player?.dispose();

                  // Remap players for pads that shifted down
                  final remapped = <int, AudioPlayer>{};
                  for (final entry in _players.entries) {
                    final newKey = entry.key > index ? entry.key - 1 : entry.key;
                    remapped[newKey] = entry.value;
                  }
                  _players
                    ..clear()
                    ..addAll(remapped);

                  // Remap padStates for pads that shifted down
                  final remappedStates = <int, PadPlayState>{};
                  for (final entry in _padStates.entries) {
                    if (entry.key == index) continue; // drop deleted pad
                    final newKey = entry.key > index ? entry.key - 1 : entry.key;
                    remappedStates[newKey] = entry.value;
                  }
                  _padStates
                    ..clear()
                    ..addAll(remappedStates);

                  setState(() => _pads.removeAt(index));
                  await _savePads();
                  if (!mounted) return;
                  Navigator.pop(ctx);
                },
                icon: const Icon(Icons.delete_outline, color: Colors.redAccent),
                label: const Text(
                  'Delete Pad',
                  style: TextStyle(color: Colors.redAccent),
                ),
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                ),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel',
                style: TextStyle(color: Colors.white54)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: pad.color,
              foregroundColor: Colors.black,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10)),
            ),
            onPressed: () async {
              setState(() => _pads[index].name = controller.text.trim());
              await _savePads();
              if (!mounted) return;
              Navigator.pop(ctx);
            },
            child: const Text('Save',
                style: TextStyle(fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
  }

  // ── Toggle grid columns ──────────────────────
  void _toggleGrid() {
    setState(() => _columnCount = _columnCount == 3 ? 4 : 3);
  }

  // ── Toggle move/reorder mode ─────────────────
  void _toggleMoveMode() {
    setState(() {
      _isMoveMode = !_isMoveMode;
      // Stop all pads when entering move mode
      if (_isMoveMode) {
        for (final entry in _padStates.entries) {
          if (entry.value != PadPlayState.stopped) {
            _players[entry.key]?.stop();
          }
        }
        _padStates.clear();
      }
    });
  }

  // ── Handle pad reorder ───────────────────────
  void _onReorder(int oldIndex, int newIndex) {
    setState(() {
      // Adjust index after removal
      if (newIndex > oldIndex) newIndex -= 1;

      // Move the pad in the list
      final pad = _pads.removeAt(oldIndex);
      _pads.insert(newIndex, pad);

      // Rebuild the player map to match new indices.
      // Collect all current player entries, then remap them.
      final oldPlayers = Map<int, AudioPlayer>.from(_players);
      _players.clear();
      for (final entry in oldPlayers.entries) {
        int idx = entry.key;
        if (idx == oldIndex) {
          idx = newIndex;
        } else if (oldIndex < newIndex && idx > oldIndex && idx <= newIndex) {
          idx -= 1;
        } else if (oldIndex > newIndex && idx >= newIndex && idx < oldIndex) {
          idx += 1;
        }
        _players[idx] = entry.value;
      }

      // Reset all pad states — safest after a reorder
      _padStates.clear();
    });
    _savePads();
  }

  // ─────────────────────────────────────────────
  // Build
  // ─────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF111114),
      appBar: _buildAppBar(),
      body: _buildGrid(),
    );
  }

  PreferredSizeWidget _buildAppBar() {
    return AppBar(
      backgroundColor: const Color(0xFF111114),
      elevation: 0,
      centerTitle: false,
      title: const Row(
        children: [
          Icon(Icons.graphic_eq, color: Color(0xFF00E5FF), size: 22),
          SizedBox(width: 8),
          Text(
            'SAMPLERS',
            style: TextStyle(
              color: Colors.white,
              fontWeight: FontWeight.w900,
              fontSize: 18,
              letterSpacing: 4,
            ),
          ),
        ],
      ),
      actions: [
        // Subtle loading indicator — only visible during background load
        if (_isLoading)
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 8),
            child: Center(
              child: SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(
                  strokeWidth: 1.8,
                  color: Color(0xFF00E5FF),
                ),
              ),
            ),
          ),
        // Move/Reorder toggle button
        Padding(
          padding: const EdgeInsets.only(right: 6),
          child: GestureDetector(
            onTap: _toggleMoveMode,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 200),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              decoration: BoxDecoration(
                color: _isMoveMode
                    ? const Color(0xFFFFB347).withOpacity(0.18)
                    : const Color(0xFF1E1E26),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: _isMoveMode
                      ? const Color(0xFFFFB347)
                      : const Color(0xFF00E5FF).withOpacity(0.3),
                ),
              ),
              child: Row(
                children: [
                  Icon(
                    _isMoveMode
                        ? Icons.check_rounded
                        : Icons.drag_indicator_rounded,
                    color: _isMoveMode
                        ? const Color(0xFFFFB347)
                        : const Color(0xFF00E5FF),
                    size: 18,
                  ),
                  const SizedBox(width: 4),
                  Text(
                    _isMoveMode ? 'DONE' : 'MOVE',
                    style: TextStyle(
                      color: _isMoveMode
                          ? const Color(0xFFFFB347)
                          : const Color(0xFF00E5FF),
                      fontWeight: FontWeight.bold,
                      fontSize: 11,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        // Grid toggle button — hidden in move mode
        if (!_isMoveMode)
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: GestureDetector(
              onTap: _toggleGrid,
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 200),
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                decoration: BoxDecoration(
                  color: const Color(0xFF1E1E26),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: const Color(0xFF00E5FF).withOpacity(0.3),
                  ),
                ),
                child: Row(
                  children: [
                    Icon(
                      _columnCount == 3
                          ? Icons.grid_view_rounded
                          : Icons.apps_rounded,
                      color: const Color(0xFF00E5FF),
                      size: 18,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      '${_columnCount}×',
                      style: const TextStyle(
                        color: Color(0xFF00E5FF),
                        fontWeight: FontWeight.bold,
                        fontSize: 13,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildGrid() {
    if (_isMoveMode) return _buildReorderableGrid();
    // Total items = pads + 1 "add" button
    final int itemCount = _pads.length + 1;

    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 8, 14, 24),
      child: GridView.builder(
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: _columnCount,
          mainAxisSpacing: 12,
          crossAxisSpacing: 12,
          childAspectRatio: 1.0,
        ),
        itemCount: itemCount,
        itemBuilder: (context, index) {
          // Last item → "+" add button
          if (index == _pads.length) return _buildAddButton();
          return _FadeInPadTile(
            key: ValueKey('pad_$index'),
            child: _buildPadTile(index),
          );
        },
      ),
    );
  }

  // ── Reorderable grid (move mode) ─────────────
  Widget _buildReorderableGrid() {
    return _DragReorderGrid(
      pads: _pads,
      columnCount: _columnCount,
      onReorder: _onReorder,
    );
  }


  // ── Individual pad tile ──────────────────────
  Widget _buildPadTile(int index) {
    final pad = _pads[index];
    final PadPlayState state = _padStates[index] ?? PadPlayState.stopped;
    final bool isPlaying = state == PadPlayState.playing;
    final bool isPaused  = state == PadPlayState.paused;
    final bool isActive  = isPlaying || isPaused;
    final bool hasFile   = pad.filePath != null;

    // Icon reflects current state
    final IconData stateIcon = isPlaying
        ? Icons.pause_rounded
        : isPaused
            ? Icons.play_arrow_rounded
            : hasFile
                ? Icons.music_note_rounded
                : Icons.music_off_rounded;

    return _AnimatedPad(
      onTap: () => _handlePadTap(index),
      onLongPress: () => _showPadOptions(index),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(18),
          color: isActive
              ? pad.color.withOpacity(0.22)
              : const Color(0xFF1C1C24),
          border: Border.all(
            color: isActive
                ? pad.color
                : hasFile
                    ? pad.color.withOpacity(0.25)
                    : Colors.white12,
            width: isActive ? 1.8 : 1.0,
          ),
          boxShadow: isActive
              ? [
                  BoxShadow(
                    color: pad.color.withOpacity(0.35),
                    blurRadius: 20,
                    spreadRadius: 1,
                  )
                ]
              : [
                  const BoxShadow(
                    color: Colors.black45,
                    blurRadius: 8,
                    offset: Offset(0, 4),
                  )
                ],
        ),
        child: Stack(
          children: [
            // Subtle gradient overlay
            Positioned.fill(
              child: Container(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(17),
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [
                      pad.color.withOpacity(isActive ? 0.12 : 0.04),
                      Colors.transparent,
                    ],
                  ),
                ),
              ),
            ),

            // Pad content
            Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  // Top: status dot + icon
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      // Active indicator dot
                      AnimatedContainer(
                        duration: const Duration(milliseconds: 150),
                        width: 8,
                        height: 8,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: isPlaying
                              ? pad.color
                              : isPaused
                                  ? pad.color.withOpacity(0.5)
                                  : Colors.transparent,
                          boxShadow: isPlaying
                              ? [BoxShadow(color: pad.color, blurRadius: 6)]
                              : [],
                        ),
                      ),
                      // State icon (play / pause / music note / off)
                      Icon(
                        stateIcon,
                        color: isActive
                            ? pad.color
                            : hasFile
                                ? pad.color.withOpacity(0.6)
                                : Colors.white24,
                        size: 16,
                      ),
                    ],
                  ),

                  // Bottom: pad name
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        pad.name.toUpperCase(),
                        style: TextStyle(
                          color: hasFile ? Colors.white : Colors.white38,
                          fontWeight: FontWeight.w700,
                          fontSize: _columnCount == 4 ? 10 : 12,
                          letterSpacing: 1.2,
                        ),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      if (!hasFile)
                        Padding(
                          padding: const EdgeInsets.only(top: 3),
                          child: Text(
                            'HOLD TO ASSIGN',
                            style: TextStyle(
                              color: pad.color.withOpacity(0.4),
                              fontSize: 8,
                              letterSpacing: 1,
                            ),
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ── "+" Add Sample Button ────────────────────
  Widget _buildAddButton() {
    return GestureDetector(
      onTap: _addSample,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(18),
          color: const Color(0xFF1C1C24),
          border: Border.all(
            color: Colors.white12,
            width: 1.0,
          ),
          boxShadow: const [
            BoxShadow(
              color: Colors.black38,
              blurRadius: 8,
              offset: Offset(0, 4),
            )
          ],
        ),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: Colors.white24,
                    width: 1.5,
                  ),
                ),
                child: const Icon(
                  Icons.add_rounded,
                  color: Colors.white38,
                  size: 22,
                ),
              ),
              const SizedBox(height: 8),
              const Text(
                'ADD',
                style: TextStyle(
                  color: Colors.white24,
                  fontSize: 10,
                  fontWeight: FontWeight.bold,
                  letterSpacing: 2,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────
// Fade-in wrapper — each pad fades in when first inserted
// ─────────────────────────────────────────────
class _FadeInPadTile extends StatefulWidget {
  final Widget child;
  const _FadeInPadTile({super.key, required this.child});

  @override
  State<_FadeInPadTile> createState() => _FadeInPadTileState();
}

class _FadeInPadTileState extends State<_FadeInPadTile>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;
  late final Animation<double> _opacity;
  late final Animation<double> _scale;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 280),
    );
    _opacity = CurvedAnimation(parent: _ctrl, curve: Curves.easeOut);
    _scale = Tween<double>(begin: 0.88, end: 1.0).animate(
      CurvedAnimation(parent: _ctrl, curve: Curves.easeOutBack),
    );
    _ctrl.forward();
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FadeTransition(
      opacity: _opacity,
      child: ScaleTransition(scale: _scale, child: widget.child),
    );
  }
}

// ─────────────────────────────────────────────
// Animated Pad wrapper — scale on tap
// ─────────────────────────────────────────────
class _AnimatedPad extends StatefulWidget {
  final Widget child;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  const _AnimatedPad({
    required this.child,
    required this.onTap,
    required this.onLongPress,
  });

  @override
  State<_AnimatedPad> createState() => _AnimatedPadState();
}

class _AnimatedPadState extends State<_AnimatedPad>
    with SingleTickerProviderStateMixin {
  late AnimationController _controller;
  late Animation<double> _scaleAnim;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 80),
      reverseDuration: const Duration(milliseconds: 120),
    );
    _scaleAnim = Tween<double>(begin: 1.0, end: 0.91).animate(
      CurvedAnimation(parent: _controller, curve: Curves.easeInOut),
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _handleTap() async {
    await _controller.forward();
    await _controller.reverse();
    widget.onTap();
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: _handleTap,
      onLongPress: widget.onLongPress,
      child: ScaleTransition(
        scale: _scaleAnim,
        child: widget.child,
      ),
    );
  }
}

// ─────────────────────────────────────────────
// Drag-to-reorder grid — no external package
// Uses LongPressDraggable + DragTarget per tile
// ─────────────────────────────────────────────
class _DragReorderGrid extends StatefulWidget {
  final List<SamplePad> pads;
  final int columnCount;
  final void Function(int oldIndex, int newIndex) onReorder;

  const _DragReorderGrid({
    required this.pads,
    required this.columnCount,
    required this.onReorder,
  });

  @override
  State<_DragReorderGrid> createState() => _DragReorderGridState();
}

class _DragReorderGridState extends State<_DragReorderGrid> {
  int? _hoveredIndex;
  int? _draggingIndex;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, constraints) {
      const double gap = 12;
      final int cols = widget.columnCount;
      final double tileSize =
          (constraints.maxWidth - 28 - (cols - 1) * gap) / cols;

      final List<Widget> tiles = [];
      for (int i = 0; i < widget.pads.length; i++) {
        tiles.add(_buildDraggableTile(i, tileSize));
      }

      return SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(14, 8, 14, 24),
        child: Wrap(
          spacing: gap,
          runSpacing: gap,
          children: tiles,
        ),
      );
    });
  }

  Widget _buildDraggableTile(int index, double size) {
    final pad = widget.pads[index];
    final bool isHovered = _hoveredIndex == index;
    final bool isDragging = _draggingIndex == index;

    final Widget tileContent = _MovePadTileContent(
      pad: pad,
      isHovered: isHovered,
      isDragging: isDragging,
    );

    return SizedBox(
      width: size,
      height: size,
      child: DragTarget<int>(
        onWillAcceptWithDetails: (details) {
          if (details.data != index) {
            setState(() => _hoveredIndex = index);
          }
          return details.data != index;
        },
        onLeave: (_) => setState(() => _hoveredIndex = null),
        onAcceptWithDetails: (details) {
          setState(() => _hoveredIndex = null);
          if (details.data != index) {
            widget.onReorder(details.data, index);
          }
        },
        builder: (context, candidateData, rejectedData) {
          return LongPressDraggable<int>(
            data: index,
            delay: const Duration(milliseconds: 250),
            onDragStarted: () => setState(() => _draggingIndex = index),
            onDragEnd: (_) => setState(() => _draggingIndex = null),
            onDraggableCanceled: (_, __) =>
                setState(() => _draggingIndex = null),
            childWhenDragging: Opacity(opacity: 0.25, child: tileContent),
            feedback: Material(
              color: Colors.transparent,
              child: SizedBox(
                width: size,
                height: size,
                child: Transform.scale(scale: 1.07, child: tileContent),
              ),
            ),
            child: tileContent,
          );
        },
      ),
    );
  }
}

// ─────────────────────────────────────────────
// Visual content of a tile in move mode
// ─────────────────────────────────────────────
class _MovePadTileContent extends StatelessWidget {
  final SamplePad pad;
  final bool isHovered;
  final bool isDragging;

  const _MovePadTileContent({
    required this.pad,
    this.isHovered = false,
    this.isDragging = false,
  });

  @override
  Widget build(BuildContext context) {
    final bool hasFile = pad.filePath != null;

    return AnimatedContainer(
      duration: const Duration(milliseconds: 150),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(18),
        color: isHovered
            ? const Color(0xFFFFB347).withOpacity(0.12)
            : const Color(0xFF1C1C24),
        border: Border.all(
          color: isHovered
              ? const Color(0xFFFFB347)
              : const Color(0xFFFFB347).withOpacity(0.4),
          width: isHovered ? 2.0 : 1.4,
        ),
        boxShadow: [
          BoxShadow(
            color: isHovered
                ? const Color(0xFFFFB347).withOpacity(0.3)
                : const Color(0xFFFFB347).withOpacity(0.08),
            blurRadius: isHovered ? 16 : 8,
            spreadRadius: 1,
          ),
        ],
      ),
      child: Stack(
        children: [
          // Gradient overlay
          Positioned.fill(
            child: Container(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(17),
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [
                    pad.color.withOpacity(0.06),
                    Colors.transparent,
                  ],
                ),
              ),
            ),
          ),
          // Drag handle top-right
          Positioned(
            top: 8,
            right: 8,
            child: AnimatedOpacity(
              duration: const Duration(milliseconds: 150),
              opacity: isDragging ? 0.3 : 0.7,
              child: const Icon(
                Icons.drag_indicator_rounded,
                color: Color(0xFFFFB347),
                size: 16,
              ),
            ),
          ),
          // Pad name + hint
          Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                Text(
                  pad.name.toUpperCase(),
                  style: TextStyle(
                    color: hasFile ? Colors.white70 : Colors.white24,
                    fontWeight: FontWeight.w700,
                    fontSize: 12,
                    letterSpacing: 1.2,
                  ),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 3),
                Text(
                  isHovered ? 'DROP HERE' : 'HOLD & DRAG',
                  style: TextStyle(
                    color: isHovered
                        ? const Color(0xFFFFB347)
                        : const Color(0xFFFFB347).withOpacity(0.45),
                    fontSize: 8,
                    fontWeight: FontWeight.bold,
                    letterSpacing: 1,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
