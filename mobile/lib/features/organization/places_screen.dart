import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/rendering.dart' show MatrixUtils;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/database/repositories/organization_repository.dart';
import '../../shared/models/media_filter.dart';
import '../../shared/widgets/empty_state_view.dart';
import 'organization_common.dart';

final _groups = FutureProvider.autoDispose.family<List<PlaceGroup>, int>((
  ref,
  columns,
) async {
  final repo = await ref.watch(organizationProvider.future);
  return repo.places(columns);
});

typedef _City = ({String name, double lon, double lat});

class _Atlas {
  final land = Path()..fillType = PathFillType.evenOdd;
  final cities = <int, List<_City>>{};

  _Atlas(Map<String, dynamic> data) {
    for (final ring in data['rings'] as List) {
      land.addPolygon([
        for (final point in ring as List)
          Offset(
            (point[0] as num).toDouble() + 180,
            90 - (point[1] as num).toDouble(),
          ),
      ], true);
    }
    for (final c in data['cities'] as List) {
      final lat = (c[3] as num).toDouble();
      (cities[lat.floor()] ??= []).add((
        name: '${c[0]}, ${c[1]}',
        lon: (c[2] as num).toDouble(),
        lat: lat,
      ));
    }
  }

  // Approximate city names are only a convenience. Filtering uses the cell.
  String? near(PlaceGroup group) {
    final lat = group.latitude;
    final lon = group.longitude;
    final factor = math.cos(lat * math.pi / 180);
    var best = math.pow(75 / 111, 2);
    String? name;
    for (var i = lat.floor() - 1; i <= lat.floor() + 1; i++) {
      for (final city in cities[i] ?? const <_City>[]) {
        final dx = ((city.lon - lon + 540) % 360 - 180) * factor;
        final dy = city.lat - lat;
        final squared = dx * dx + dy * dy;
        if (squared < best) {
          best = squared;
          name = city.name;
        }
      }
    }
    return name;
  }
}

final _atlas = FutureProvider.autoDispose((ref) async {
  final text = await rootBundle.loadString('assets/map/earth.json');
  return _Atlas(jsonDecode(text) as Map<String, dynamic>);
});

String _coordinates(PlaceGroup g) =>
    '${g.latitude.toStringAsFixed(3)}°, ${g.longitude.toStringAsFixed(3)}°';

Offset _point(PlaceGroup g) => Offset(g.longitude + 180, 90 - g.latitude);

class PlacesScreen extends ConsumerStatefulWidget {
  const PlacesScreen({super.key});
  @override
  ConsumerState<PlacesScreen> createState() => _PlacesScreenState();
}

class _PlacesScreenState extends ConsumerState<PlacesScreen> {
  final _transform = TransformationController();
  int _columns = 12;

  @override
  void dispose() {
    _transform.dispose();
    super.dispose();
  }

  void _recluster() {
    final scale = _transform.value.getMaxScaleOnAxis();
    final columns =
        12 * (1 << (math.log(scale) / math.ln2).round().clamp(0, 10));
    if (columns != _columns) setState(() => _columns = columns);
  }

  void _zoom(Size size, double scale, [PlaceGroup? focus]) {
    final center = size.center(Offset.zero);
    final scene = focus == null
        ? _transform.toScene(center)
        : _point(focus) * (size.width / 360);
    final zoom = scale.clamp(1.0, 1024.0);
    final delta = center - scene * zoom;
    _transform.value = Matrix4.diagonal3Values(zoom, zoom, 1)
      ..setTranslationRaw(
        delta.dx.clamp(size.width * (1 - zoom), 0.0),
        delta.dy.clamp(size.height * (1 - zoom), 0.0),
        0,
      );
    _recluster();
  }

  Future<void> _open(_Atlas atlas, PlaceGroup g) async {
    await openGroup(
      context,
      atlas.near(g) ?? _coordinates(g),
      MediaFilter(cell: g.cell),
    );
    if (mounted) ref.invalidate(_groups(_columns));
  }

  @override
  Widget build(BuildContext context) {
    final atlas = ref.watch(_atlas);
    final groups = ref.watch(_groups(_columns));
    return Scaffold(
      appBar: AppBar(
        title: const Text('Places'),
        actions: [
          IconButton(
            tooltip: 'Reset map',
            icon: const Icon(Icons.public),
            onPressed: () {
              _transform.value = Matrix4.identity();
              _recluster();
            },
          ),
        ],
      ),
      body: showGroups(
        atlas,
        (earth) => showGroups(groups, (all) {
          if (all.isEmpty) {
            return const EmptyStateView(
              icon: Icons.location_off_outlined,
              title: 'No locations yet',
              subtitle: 'Photos and videos with GPS coordinates in your library appear here.',
            );
          }
          return LayoutBuilder(
            builder: (context, constraints) {
              final width = math.min(
                constraints.maxWidth,
                constraints.maxHeight * 1.15,
              );
              final size = Size(width, width / 2);
              return Column(
                children: [
                  SizedBox.fromSize(
                    size: size,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(20),
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          InteractiveViewer(
                            transformationController: _transform,
                            maxScale: 1024,
                            onInteractionEnd: (_) => _recluster(),
                            child: CustomPaint(
                              painter: _LandPainter(
                                earth,
                                Theme.of(context).brightness,
                              ),
                            ),
                          ),
                          AnimatedBuilder(
                            animation: _transform,
                            builder: (_, _) => Stack(
                              children: [
                                for (final g in all)
                                  if (_inView(size, g)) _marker(size, earth, g),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  Row(
                    children: [
                      const SizedBox(width: 16),
                      const Expanded(
                        child: Text(
                          'Offline · Natural Earth',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      IconButton(
                        tooltip: 'Zoom out',
                        onPressed: () => _zoom(
                          size,
                          _transform.value.getMaxScaleOnAxis() / 2,
                        ),
                        icon: const Icon(Icons.remove),
                      ),
                      IconButton(
                        tooltip: 'Zoom in',
                        onPressed: () => _zoom(
                          size,
                          _transform.value.getMaxScaleOnAxis() * 2,
                        ),
                        icon: const Icon(Icons.add),
                      ),
                    ],
                  ),
                  Expanded(
                    child: ListView.builder(
                      key: ValueKey(_columns),
                      itemCount: all.length,
                      itemBuilder: (_, i) {
                        final group = all[i];
                        final city = earth.near(group);
                        return ListTile(
                          leading: IconButton(
                            icon: const Icon(Icons.my_location_outlined),
                            tooltip: 'Center and zoom',
                            onPressed: () => _zoom(
                              size,
                              _transform.value.getMaxScaleOnAxis() * 4,
                              group,
                            ),
                          ),
                          title: Text(
                            city == null ? _coordinates(group) : 'Near $city',
                          ),
                          subtitle: Text(
                            '${group.count} items · ${_coordinates(group)}',
                          ),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: () => _open(earth, group),
                        );
                      },
                    ),
                  ),
                ],
              );
            },
          );
        }, () => ref.invalidate(_groups(_columns))),
        () => ref.invalidate(_atlas),
      ),
    );
  }

  Offset _screen(Size size, PlaceGroup group) => MatrixUtils.transformPoint(
    _transform.value,
    _point(group) * (size.width / 360),
  );
  bool _inView(Size size, PlaceGroup group) =>
      (Offset.zero & size).inflate(0.1).contains(_screen(size, group));

  Widget _marker(Size size, _Atlas atlas, PlaceGroup g) {
    final center = _screen(size, g);
    final scheme = Theme.of(context).colorScheme;
    return Positioned(
      left: center.dx.clamp(20.0, math.max(20.0, size.width - 20)) - 20,
      top: center.dy.clamp(20.0, math.max(20.0, size.height - 20)) - 20,
      child: Tooltip(
        message: '${g.count} items · ${_coordinates(g)}',
        child: Material(
          elevation: 3,
          shape: const CircleBorder(),
          color: scheme.primary,
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: () => _open(atlas, g),
            child: SizedBox.square(
              dimension: 40,
              child: Center(
                child: FittedBox(
                  child: Text(
                    '${g.count}',
                    style: TextStyle(
                      color: scheme.onPrimary,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _LandPainter extends CustomPainter {
  _LandPainter(this.atlas, this.brightness);
  final _Atlas atlas;
  final Brightness brightness;

  @override
  void paint(Canvas canvas, Size size) {
    final dark = brightness == Brightness.dark;
    canvas.drawColor(
      dark ? const Color(0xff102940) : const Color(0xffd4e8fc),
      BlendMode.srcOver,
    );
    canvas.scale(size.width / 360, size.height / 180);
    canvas.drawPath(
      atlas.land,
      Paint()..color = dark ? const Color(0xff446960) : const Color(0xfffcfbf0),
    );
    final grid = Paint()
      ..strokeWidth = 0
      ..color = const Color(0x23648ca0);
    for (var x = 30.0; x < 360; x += 30) {
      canvas.drawLine(Offset(x, 0), Offset(x, 180), grid);
    }
    for (var y = 30.0; y < 180; y += 30) {
      canvas.drawLine(Offset(0, y), Offset(360, y), grid);
    }
  }

  @override
  bool shouldRepaint(_LandPainter oldDelegate) =>
      oldDelegate.brightness != brightness || oldDelegate.atlas != atlas;
}
