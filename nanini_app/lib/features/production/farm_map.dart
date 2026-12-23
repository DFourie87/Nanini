import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';

import '../../core/widgets/nanini_app_bar.dart';
import '../../theme/nanini_theme.dart';
import 'production_models.dart';

/// Somewhere in Limpopo, for a farm with nothing drawn yet.
const kFarmMapStart = LatLng(-23.9, 29.45);

/// Where each farm is (a point on it), by its name: the map opens there
/// until the farm's blocks are drawn.
const kFarmPoints = <String, LatLng>{
  'limpopodraai': LatLng(-23.355041661264437, 27.578083324438964),
  'haaskraal': LatLng(-22.915568686018542, 28.09370030110356),
  'doornbult': LatLng(-23.790491850960464, 29.440924096864556),
};

/// The point to open [farmName]'s map on, or null when it isn't known.
LatLng? farmPoint(String? farmName) {
  final n = (farmName ?? '').toLowerCase();
  for (final e in kFarmPoints.entries) {
    if (n.contains(e.key)) return e.value;
  }
  return null;
}

/// The map tiles: satellite photos (Esri World Imagery) with roads and
/// names on top.
List<Widget> mapTiles() => [
      TileLayer(
        urlTemplate: 'https://server.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer/tile/{z}/{y}/{x}',
        userAgentPackageName: 'com.naniniboerdery.nanini_app',
        maxNativeZoom: 19,
      ),
      TileLayer(
        urlTemplate: 'https://server.arcgisonline.com/ArcGIS/rest/services/Reference/World_Transportation/MapServer/tile/{z}/{y}/{x}',
        userAgentPackageName: 'com.naniniboerdery.nanini_app',
        maxNativeZoom: 19,
      ),
      TileLayer(
        urlTemplate: 'https://server.arcgisonline.com/ArcGIS/rest/services/Reference/World_Boundaries_and_Places/MapServer/tile/{z}/{y}/{x}',
        userAgentPackageName: 'com.naniniboerdery.nanini_app',
        maxNativeZoom: 19,
      ),
    ];

Widget mapCredit() => Align(
      alignment: Alignment.bottomRight,
      child: Container(
        margin: const EdgeInsets.all(4),
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        color: NaniniColors.paper.withValues(alpha: 0.8),
        child: const Text('Imagery © Esri, Maxar, Earthstar Geographics',
            style: TextStyle(fontSize: 10, color: NaniniColors.muted)),
      ),
    );

/// A field's colour on the map: fields green, blocks amber, nethouses red.
Color blockColor(String kind) => switch (kind) { 'block' => NaniniColors.amber, 'nethouse' => NaniniColors.rust, _ => NaniniColors.green };

/// The block under [p]: the smallest outline holding it (one inside another).
ProductionBlock? blockAt(LatLng p, List<ProductionBlock> blocks) {
  final hits = blocks.where((b) => pointInPolygon(p, b.boundary)).toList()
    ..sort((a, b) => polygonAreaHa(a.boundary).compareTo(polygonAreaHa(b.boundary)));
  return hits.firstOrNull;
}

/// The farm's map: each field, block and nethouse drawn on it, coloured by
/// kind with its name (and what's in it); tap one to pick it.
class FarmMap extends StatefulWidget {
  const FarmMap({super.key, required this.blocks, required this.labelOf, this.selectedId, required this.onSelect, this.tiles = true, this.centre});
  final List<ProductionBlock> blocks;

  /// Where the farm is: the map opens there until blocks are drawn.
  final LatLng? centre;

  /// The text on a block (its name and crop).
  final String Function(ProductionBlock) labelOf;
  final String? selectedId;
  final ValueChanged<ProductionBlock?> onSelect;

  /// False in tests (no map photos).
  final bool tiles;

  @override
  State<FarmMap> createState() => _FarmMapState();
}

class _FarmMapState extends State<FarmMap> {
  final controller = MapController();
  var _ready = false;
  String? _fittedFor;

  List<LatLng> get _allPoints => [for (final b in widget.blocks) ...b.boundary];

  void fit() {
    final pts = _allPoints;
    if (pts.isEmpty) return;
    if (pts.length == 1) {
      controller.move(pts.first, 16);
      return;
    }
    controller.fitCamera(CameraFit.coordinates(coordinates: pts, padding: const EdgeInsets.all(40), maxZoom: 18));
  }

  @override
  void didUpdateWidget(FarmMap old) {
    super.didUpdateWidget(old);
    // Another farm (or its first outline came in): show all of it.
    final key = widget.blocks.map((b) => b.id).join(',');
    if (_ready && key != _fittedFor && _allPoints.isNotEmpty) {
      _fittedFor = key;
      WidgetsBinding.instance.addPostFrameCallback((_) => mounted ? fit() : null);
    }
    final sel = widget.blocks.where((b) => b.id == widget.selectedId).firstOrNull;
    if (_ready && sel != null && sel.id != old.selectedId && sel.boundary.length >= 3) {
      final bounds = LatLngBounds.fromPoints(sel.boundary);
      if (!controller.camera.visibleBounds.containsBounds(bounds)) {
        controller.fitCamera(CameraFit.bounds(bounds: bounds, padding: const EdgeInsets.all(80), maxZoom: 18));
      }
    }
  }

  Future<void> _search() async {
    final place = await showDialog<LatLng>(context: context, builder: (_) => const _PlaceSearch());
    if (place != null) controller.move(place, 15);
  }

  @override
  Widget build(BuildContext context) {
    final pts = _allPoints;
    final drawn = widget.blocks.where((b) => b.boundary.length >= 3).toList();
    return ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: Stack(
        children: [
          FlutterMap(
            mapController: controller,
            options: MapOptions(
              initialCenter: widget.centre ?? kFarmMapStart,
              initialZoom: widget.centre == null ? 12 : 15,
              maxZoom: 20,
              initialCameraFit: pts.length >= 2 ? CameraFit.coordinates(coordinates: pts, padding: const EdgeInsets.all(40), maxZoom: 18) : null,
              onMapReady: () {
                _ready = true;
                _fittedFor = widget.blocks.map((b) => b.id).join(',');
              },
              onTap: (_, p) => widget.onSelect(blockAt(p, drawn)),
            ),
            children: [
              if (widget.tiles) ...mapTiles(),
              PolygonLayer(polygons: [
                for (final b in drawn)
                  Polygon(
                    points: b.boundary,
                    color: blockColor(b.kind).withValues(alpha: b.id == widget.selectedId ? 0.45 : 0.25),
                    borderColor: b.id == widget.selectedId ? NaniniColors.paper : blockColor(b.kind),
                    borderStrokeWidth: b.id == widget.selectedId ? 4 : 2,
                    label: widget.labelOf(b),
                    labelStyle: const TextStyle(color: NaniniColors.paper, fontWeight: FontWeight.w700, fontSize: 13, shadows: [Shadow(blurRadius: 3)]),
                  ),
              ]),
              const Scalebar(alignment: Alignment.bottomLeft, textStyle: TextStyle(color: NaniniColors.paper, fontWeight: FontWeight.w600)),
            ],
          ),
          if (widget.tiles) mapCredit(),
          Positioned(
            top: 10,
            left: 10,
            child: _MapChip(
              icon: Icons.search,
              label: 'Find a place',
              onTap: _search,
            ),
          ),
          Positioned(
            top: 10,
            right: 10,
            child: Column(
              children: [
                _MapButton(icon: Icons.add, tooltip: 'Zoom in', onTap: () => controller.move(controller.camera.center, controller.camera.zoom + 1)),
                _MapButton(icon: Icons.remove, tooltip: 'Zoom out', onTap: () => controller.move(controller.camera.center, controller.camera.zoom - 1)),
                const SizedBox(height: 10),
                if (pts.isNotEmpty) _MapButton(icon: Icons.center_focus_strong, tooltip: 'Show the whole farm', onTap: fit),
              ],
            ),
          ),
          if (drawn.isEmpty)
            Positioned(
              left: 12,
              right: 12,
              bottom: 36,
              child: Center(
                child: _MapChip(icon: Icons.info_outline, label: 'Find the farm, then add a field and draw it on the map', onTap: _search),
              ),
            ),
        ],
      ),
    );
  }
}

class _MapButton extends StatelessWidget {
  const _MapButton({required this.icon, required this.tooltip, required this.onTap});
  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 2),
        child: Material(
          color: NaniniColors.paper,
          elevation: 2,
          borderRadius: BorderRadius.circular(8),
          child: IconButton(tooltip: tooltip, icon: Icon(icon, color: NaniniColors.ink), onPressed: onTap),
        ),
      );
}

class _MapChip extends StatelessWidget {
  const _MapChip({required this.icon, required this.label, required this.onTap});
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => Material(
        color: NaniniColors.paper,
        elevation: 2,
        borderRadius: BorderRadius.circular(24),
        child: InkWell(
          borderRadius: BorderRadius.circular(24),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: Row(mainAxisSize: MainAxisSize.min, children: [Icon(icon, size: 18, color: NaniniColors.muted), const SizedBox(width: 8), Flexible(child: Text(label))]), // a long label wraps on a phone
          ),
        ),
      );
}

/// Find a place by name (OpenStreetMap's search), or type coordinates
/// ("-23.91, 29.45").
class _PlaceSearch extends StatefulWidget {
  const _PlaceSearch();
  @override
  State<_PlaceSearch> createState() => _PlaceSearchState();
}

class _PlaceSearchState extends State<_PlaceSearch> {
  final ctrl = TextEditingController();
  List<(String, LatLng)> found = [];
  String? note;
  bool busy = false;

  Future<void> go() async {
    final q = ctrl.text.trim();
    if (q.isEmpty) return;
    final coords = parseCoordinates(q);
    if (coords != null) {
      Navigator.pop(context, coords);
      return;
    }
    setState(() {
      busy = true;
      note = null;
    });
    try {
      final uri = Uri.https('nominatim.openstreetmap.org', '/search', {'q': q, 'format': 'json', 'limit': '6', 'countrycodes': 'za'});
      final res = await http.get(uri, headers: {'User-Agent': 'NaniniHub/1.0'});
      final list = (jsonDecode(res.body) as List).cast<Map<String, dynamic>>();
      setState(() {
        found = [for (final r in list) (r['display_name'] as String, LatLng(double.parse(r['lat'] as String), double.parse(r['lon'] as String)))];
        note = found.isEmpty ? 'Nothing found -- try the nearest town, or type the coordinates.' : null;
      });
    } catch (_) {
      setState(() => note = 'Could not search (no internet?). Type the coordinates instead, e.g. -23.91, 29.45');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Find a place'),
        content: SizedBox(
          width: 440,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: ctrl,
                autofocus: true,
                decoration: InputDecoration(
                  labelText: 'Town, farm or road -- or coordinates',
                  hintText: 'e.g. Swartwater, or -23.91, 29.45',
                  suffixIcon: IconButton(icon: const Icon(Icons.search), onPressed: busy ? null : go),
                ),
                onSubmitted: (_) => go(),
              ),
              if (busy) const Padding(padding: EdgeInsets.all(12), child: LinearProgressIndicator()),
              if (note != null) Padding(padding: const EdgeInsets.only(top: 12), child: Text(note!, style: const TextStyle(color: NaniniColors.muted))),
              for (final (name, at) in found)
                ListTile(dense: true, leading: const Icon(Icons.place_outlined), title: Text(name), onTap: () => Navigator.pop(context, at)),
            ],
          ),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close'))],
      );
}

/// "-23.91, 29.45" (or with spaces only) -> the point; null for anything else.
LatLng? parseCoordinates(String s) {
  final m = RegExp(r'^\s*(-?\d{1,2}(?:\.\d+)?)\s*[,; ]\s*(-?\d{1,3}(?:\.\d+)?)\s*$').firstMatch(s);
  if (m == null) return null;
  final lat = double.parse(m.group(1)!), lng = double.parse(m.group(2)!);
  if (lat.abs() > 90 || lng.abs() > 180) return null;
  return LatLng(lat, lng);
}

/// Draw a field, block or nethouse: tap its corners on the map, one after
/// the other. Returns the outline, or null when cancelled.
class BlockDrawPage extends StatefulWidget {
  const BlockDrawPage({super.key, required this.name, required this.kind, this.start = const [], this.others = const [], this.tiles = true, this.centre});

  /// Where the farm is: the map opens there when nothing is drawn yet.
  final LatLng? centre;
  final String name;
  final String kind;
  final List<LatLng> start;

  /// The farm's other blocks, shown faintly to draw next to.
  final List<ProductionBlock> others;
  final bool tiles;
  @override
  State<BlockDrawPage> createState() => _BlockDrawPageState();
}

class _BlockDrawPageState extends State<BlockDrawPage> {
  final controller = MapController();
  late final List<LatLng> pts = [...widget.start];

  /// Corners (any shape), or a circle (a pivot): its centre and radius.
  var circle = false;
  LatLng? centre;
  double? radius;
  final radiusCtrl = TextEditingController();

  @override
  void dispose() {
    radiusCtrl.dispose();
    super.dispose();
  }

  /// A circle: the first tap is the centre, the next one the edge.
  void _tap(LatLng p) => setState(() {
        if (!circle) return pts.add(p);
        if (centre == null) {
          centre = p;
        } else {
          radius = const Distance().as(LengthUnit.Meter, centre!, p);
          radiusCtrl.text = radius!.round().toString();
        }
        _circle();
      });

  void _circle() {
    pts
      ..clear()
      ..addAll(centre != null && (radius ?? 0) > 0 ? circlePoints(centre!, radius!) : const []);
  }

  void _restart() => setState(() {
        pts.clear();
        centre = null;
        radius = null;
        radiusCtrl.clear();
      });

  @override
  Widget build(BuildContext context) {
    final around = [...widget.start, for (final b in widget.others) ...b.boundary];
    final area = pts.length >= 3 ? polygonAreaHa(pts) : null;
    final colour = blockColor(widget.kind);
    return Scaffold(
      appBar: NaniniAppBar(title: 'Draw ${widget.name}'),
      body: Stack(
        children: [
          FlutterMap(
            mapController: controller,
            options: MapOptions(
              initialCenter: widget.centre ?? kFarmMapStart,
              initialZoom: widget.centre == null ? 12 : 15,
              maxZoom: 20,
              initialCameraFit: around.length >= 2 ? CameraFit.coordinates(coordinates: around, padding: const EdgeInsets.all(60), maxZoom: 18) : null,
              onTap: (_, p) => _tap(p),
            ),
            children: [
              if (widget.tiles) ...mapTiles(),
              PolygonLayer(polygons: [
                for (final b in widget.others.where((b) => b.boundary.length >= 3))
                  Polygon(points: b.boundary, color: blockColor(b.kind).withValues(alpha: 0.12), borderColor: blockColor(b.kind).withValues(alpha: 0.6), borderStrokeWidth: 1, label: b.name,
                      labelStyle: const TextStyle(color: NaniniColors.paper, fontSize: 11, shadows: [Shadow(blurRadius: 3)])),
                if (pts.length >= 3) Polygon(points: pts, color: colour.withValues(alpha: 0.35), borderColor: NaniniColors.paper, borderStrokeWidth: 3),
              ]),
              if (pts.length == 2) PolylineLayer(polylines: [Polyline(points: pts, color: NaniniColors.paper, strokeWidth: 3)]),
              MarkerLayer(markers: [
                if (circle && centre != null)
                  Marker(
                    point: centre!,
                    width: 22,
                    height: 22,
                    child: Container(decoration: BoxDecoration(color: colour, shape: BoxShape.circle, border: Border.all(color: NaniniColors.paper, width: 3))),
                  ),
                // Corner dots; none on a circle (a pivot drawn before).
                if (!circle && pts.length <= 30)
                  for (final (i, p) in pts.indexed)
                  Marker(
                    point: p,
                    width: 22,
                    height: 22,
                    child: Container(
                      decoration: BoxDecoration(color: i == 0 ? colour : NaniniColors.paper, shape: BoxShape.circle, border: Border.all(color: colour, width: 3)),
                    ),
                  ),
              ]),
              const Scalebar(alignment: Alignment.bottomLeft, textStyle: TextStyle(color: NaniniColors.paper, fontWeight: FontWeight.w600)),
            ],
          ),
          if (widget.tiles) mapCredit(),
          Positioned(
            top: 10,
            right: 10,
            child: Column(children: [
              _MapButton(icon: Icons.add, tooltip: 'Zoom in', onTap: () => controller.move(controller.camera.center, controller.camera.zoom + 1)),
              _MapButton(icon: Icons.remove, tooltip: 'Zoom out', onTap: () => controller.move(controller.camera.center, controller.camera.zoom - 1)),
            ]),
          ),
          Positioned(
            top: 10,
            left: 10,
            child: _MapChip(
              icon: Icons.search,
              label: 'Find a place',
              onTap: () async {
                final place = await showDialog<LatLng>(context: context, builder: (_) => const _PlaceSearch());
                if (place != null) controller.move(place, 16);
              },
            ),
          ),
          Positioned(
            left: 12,
            right: 12,
            bottom: 34,
            child: Card(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Wrap(
                  spacing: 10,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    SegmentedButton<bool>(
                      key: const Key('draw_shape'),
                      showSelectedIcon: false,
                      style: SegmentedButton.styleFrom(selectedBackgroundColor: NaniniColors.rust, selectedForegroundColor: NaniniColors.paper),
                      segments: const [
                        ButtonSegment(value: false, label: Text('Corners'), icon: Icon(Icons.pentagon_outlined)),
                        ButtonSegment(value: true, label: Text('Circle (pivot)'), icon: Icon(Icons.circle_outlined)),
                      ],
                      selected: {circle},
                      onSelectionChanged: (v) {
                        _restart();
                        setState(() => circle = v.first);
                      },
                    ),
                    Text(
                      circle
                          ? centre == null
                              ? 'Tap the centre of the pivot.'
                              : pts.isEmpty
                                  ? 'Now tap its edge, or type the radius.'
                                  : 'Radius ${radius!.round()} m, ${fmtHa(area)}'
                          : pts.isEmpty
                              ? 'Tap the corners of ${widget.name} on the map, one after the other.'
                              : pts.length < 3
                                  ? '${pts.length} corner${pts.length == 1 ? '' : 's'} -- tap the next one.'
                                  : '${pts.length} corners, ${fmtHa(area)}',
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    if (circle && centre != null)
                      SizedBox(
                        width: 130,
                        child: TextField(
                          key: const Key('draw_radius'),
                          controller: radiusCtrl,
                          keyboardType: const TextInputType.numberWithOptions(decimal: true),
                          decoration: const InputDecoration(labelText: 'Radius (m)', isDense: true),
                          onChanged: (v) => setState(() {
                            radius = double.tryParse(v.replaceAll(',', '.'));
                            _circle();
                          }),
                        ),
                      ),
                    if (!circle) OutlinedButton.icon(onPressed: pts.isEmpty ? null : () => setState(pts.removeLast), icon: const Icon(Icons.undo), label: const Text('Undo')),
                    OutlinedButton.icon(onPressed: pts.isEmpty && centre == null ? null : _restart, icon: const Icon(Icons.delete_outline), label: const Text('Start again')),
                    FilledButton.icon(
                      key: const Key('draw_save'),
                      onPressed: pts.length >= 3 ? () => Navigator.pop(context, pts) : null,
                      icon: const Icon(Icons.check),
                      label: const Text('Save outline'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
