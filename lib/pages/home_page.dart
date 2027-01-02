import 'package:flutter/material.dart';

import '../models/slam_map.dart';
import '../services/session_controller.dart';
import '../widgets/pill_button.dart';
import 'walk_page.dart';

class HomePage extends StatefulWidget {
  const HomePage({super.key, required this.session});

  final SessionController session;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  List<SavedMapSummary> _savedMaps = const [];
  bool _loadingMaps = true;

  @override
  void initState() {
    super.initState();
    _refreshMaps();
  }

  Future<void> _refreshMaps() async {
    final maps = await widget.session.listSavedMaps();
    if (!mounted) return;
    setState(() {
      _savedMaps = maps;
      _loadingMaps = false;
    });
  }

  Future<void> _startMapping() async {
    widget.session.startMappingSession();
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => WalkPage(session: widget.session),
    ));
    await _refreshMaps();
  }

  Future<void> _navigateMap(SavedMapSummary summary) async {
    final loaded = await widget.session.loadSavedMap(summary.id);
    if (!mounted) return;
    if (loaded == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not load saved map')),
      );
      return;
    }
    widget.session.startNavigationSession(loaded);
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => WalkPage(session: widget.session),
    ));
    await _refreshMaps();
  }

  Future<void> _deleteMap(SavedMapSummary summary) async {
    final ok = await widget.session.deleteSavedMap(summary.id);
    if (ok) await _refreshMaps();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Column(
        children: [
          Container(
            width: double.infinity,
            padding: const EdgeInsets.only(top: 64, bottom: 28),
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Colors.white, Color(0xFF1E96D6)],
                stops: [0.05, 0.95],
              ),
              borderRadius: BorderRadius.only(
                bottomLeft: Radius.circular(48),
                bottomRight: Radius.circular(48),
              ),
            ),
            child: Column(
              children: [
                const Text(
                  'Step Check',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 44,
                    fontWeight: FontWeight.w900,
                    height: 1.05,
                  ),
                ),
                const SizedBox(height: 6),
                const Text(
                  'Offline 3D SLAM Mapping & Navigation',
                  style: TextStyle(
                    color: Colors.white70,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 20),
                PillButton(
                  label: 'New Map',
                  onPressed: _startMapping,
                  background: const Color(0xFFA5DCFB),
                  foreground: const Color(0xFF1F3F8F),
                  fontSize: 24,
                  padding: const EdgeInsets.symmetric(horizontal: 34, vertical: 12),
                ),
              ],
            ),
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 18, 20, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      const Text(
                        'Saved Offline Maps',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w800,
                          color: Color(0xFF1E293B),
                        ),
                      ),
                      const Spacer(),
                      IconButton(
                        icon: const Icon(Icons.refresh, size: 20),
                        tooltip: 'Refresh maps',
                        onPressed: _refreshMaps,
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Expanded(
                    child: _loadingMaps
                        ? const Center(child: CircularProgressIndicator())
                        : _savedMaps.isEmpty
                            ? const Center(
                                child: Text(
                                  'No saved maps yet.\nTap "New Map", walk & mark waypoints,\nthen save your map for offline navigation.',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    color: Color(0xFF64748B),
                                    fontSize: 13,
                                    height: 1.45,
                                  ),
                                ),
                              )
                            : ListView.separated(
                                itemCount: _savedMaps.length,
                                separatorBuilder: (_, _) => const SizedBox(height: 10),
                                itemBuilder: (_, i) {
                                  final m = _savedMaps[i];
                                  return Card(
                                    elevation: 0,
                                    color: Colors.white,
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(14),
                                    ),
                                    child: ListTile(
                                      contentPadding: const EdgeInsets.symmetric(
                                        horizontal: 14,
                                        vertical: 6,
                                      ),
                                      title: Text(
                                        m.name,
                                        style: const TextStyle(
                                          fontWeight: FontWeight.w800,
                                          fontSize: 15,
                                        ),
                                      ),
                                      subtitle: Text(
                                        '${m.pointCount} pts • ${m.planeCount} planes • '
                                        '${m.waypointCount} pins • ${m.keyframeCount} kf',
                                        style: const TextStyle(fontSize: 11.5),
                                      ),
                                      trailing: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          IconButton(
                                            icon: const Icon(
                                              Icons.delete_outline,
                                              color: Color(0xFFDC2626),
                                              size: 20,
                                            ),
                                            onPressed: () => _deleteMap(m),
                                          ),
                                          FilledButton.tonalIcon(
                                            onPressed: () => _navigateMap(m),
                                            icon: const Icon(Icons.navigation, size: 16),
                                            label: const Text('Go'),
                                          ),
                                        ],
                                      ),
                                    ),
                                  );
                                },
                              ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
