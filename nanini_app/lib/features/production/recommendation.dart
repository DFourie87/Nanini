import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../../core/widgets/dialog_error.dart';
import '../../core/widgets/nanini_app_bar.dart';
import '../../core/widgets/toast.dart';
import '../../theme/nanini_theme.dart';
import 'chemical_finder.dart';
import 'production_data.dart';
import 'production_models.dart';

// Production > Stock > Chemical list > Recommendation: tap the crop, then the
// pest, disease or weeds on it (with a photo of what it does, to tell them
// apart), then the chemicals registered for it and their label rates.

/// Step 1: the crop.
class RecommendationCropPage extends StatefulWidget {
  const RecommendationCropPage({super.key, required this.data, required this.farmId});
  final ProductionData data;
  final String farmId;

  @override
  State<RecommendationCropPage> createState() => _RecommendationCropPageState();
}

class _RecommendationCropPageState extends State<RecommendationCropPage> {
  String search = '';

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: const NaniniAppBar(title: 'Recommendation: crop'),
        body: ListenableBuilder(
          listenable: widget.data,
          builder: (context, _) {
            final crops = finderCrops(widget.data.labelUses);
            final shown = [for (final c in crops) if (c.toLowerCase().contains(search.toLowerCase())) c];
            return _PickList(
              question: 'Which crop?',
              hint: 'Search crops',
              searchKey: const Key('rec_crop_search'),
              onSearch: (v) => setState(() => search = v.trim()),
              empty: widget.data.labelUses.isEmpty ? 'No label rates yet.' : 'No crop on the labels has that name.',
              children: [
                for (final c in shown)
                  ListTile(
                    key: Key('rec_crop_${finderKey(c)}'),
                    title: Text(c),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => RecommendationTargetPage(data: widget.data, farmId: widget.farmId, crop: c))),
                  ),
              ],
            );
          },
        ),
      );
}

/// Step 2: the pest, disease or weeds on [crop], each with a photo of what it
/// does (tap it to see it big, or to add our own).
class RecommendationTargetPage extends StatefulWidget {
  const RecommendationTargetPage({super.key, required this.data, required this.farmId, required this.crop});
  final ProductionData data;
  final String farmId;
  final String crop;

  @override
  State<RecommendationTargetPage> createState() => _RecommendationTargetPageState();
}

class _RecommendationTargetPageState extends State<RecommendationTargetPage> {
  String search = '';

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: NaniniAppBar(title: 'Recommendation: ${widget.crop}'),
        body: ListenableBuilder(
          listenable: widget.data,
          builder: (context, _) {
            final data = widget.data;
            final standalone = finderStandalone(data.labelUses.map((u) => u.pest));
            final targets = finderPests(finderUsesForCrop(data.labelUses, widget.crop), standalone);
            final shown = [for (final t in targets) if (t.toLowerCase().contains(search.toLowerCase())) t];
            final cropKey = finderKey(widget.crop);
            return _PickList(
              question: 'Which pest, disease or weeds?',
              hint: 'Search targets',
              searchKey: const Key('rec_target_search'),
              onSearch: (v) => setState(() => search = v.trim()),
              empty: 'No target on the labels for ${widget.crop} has that name.',
              children: [
                for (final t in shown)
                  ListTile(
                    key: Key('rec_target_${finderKey(t)}'),
                    minVerticalPadding: 8,
                    leading: _Thumb(
                      key: Key('rec_photo_${finderKey(t)}'),
                      data: data,
                      photo: targetPhotoFor(data.targetPhotos, cropKey, finderKey(t)),
                      onTap: (photo) => showTargetPhoto(context, data, crop: widget.crop, target: t, photo: photo),
                    ),
                    title: Text(t),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => Navigator.of(context).push(MaterialPageRoute(
                        builder: (_) => RecommendationResultPage(data: data, farmId: widget.farmId, crop: widget.crop, target: t))),
                  ),
              ],
            );
          },
        ),
      );
}

/// Step 3: the chemicals registered for [target] on [crop], the ones in the
/// shed first, with their label rates.
class RecommendationResultPage extends StatelessWidget {
  const RecommendationResultPage({super.key, required this.data, required this.farmId, required this.crop, required this.target});
  final ProductionData data;
  final String farmId;
  final String crop;
  final String target;

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: NaniniAppBar(title: '$crop: $target'),
        body: ListenableBuilder(
          listenable: data,
          builder: (context, _) {
            final picks = findChemicals(data, farmId, crop, target);
            return ListView(
              padding: EdgeInsets.fromLTRB(12, 12, 12, 12 + MediaQuery.paddingOf(context).bottom),
              children: [
                if (picks.isEmpty) const Text('No chemical\'s label has it.', style: TextStyle(color: NaniniColors.muted)),
                for (final x in picks) finderPickCard(context, x, crop),
              ],
            );
          },
        ),
      );
}

/// A question, a search box and the list to tap from.
class _PickList extends StatelessWidget {
  const _PickList({required this.question, required this.hint, required this.searchKey, required this.onSearch, required this.empty, required this.children});
  final String question;
  final String hint;
  final Key searchKey;
  final ValueChanged<String> onSearch;
  final String empty;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => ListView(
        padding: EdgeInsets.only(bottom: 12 + MediaQuery.paddingOf(context).bottom),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: Text(question, style: Theme.of(context).textTheme.titleMedium),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: TextField(key: searchKey, decoration: InputDecoration(hintText: hint, prefixIcon: const Icon(Icons.search)), onChanged: onSearch),
          ),
          if (children.isEmpty) Padding(padding: const EdgeInsets.all(16), child: Text(empty, style: const TextStyle(color: NaniniColors.muted))),
          ...children,
        ],
      );
}

/// Our own photos, once downloaded.
final _ownPhotos = <String, Future<Uint8List>>{};

Future<Uint8List> _ownPhoto(ProductionData data, String path) => _ownPhotos[path] ??= data.repo.downloadTargetPhoto(path)..catchError((Object _) {
      _ownPhotos.remove(path);
      return Uint8List(0);
    });

/// [photo] as an image (a free one from the web, or our own).
Widget _image(ProductionData data, TargetPhoto photo, {BoxFit fit = BoxFit.cover}) {
  Widget broken(BuildContext _, Object _, StackTrace? _) => const Center(child: Icon(Icons.broken_image_outlined, color: NaniniColors.muted));
  if (!photo.isOwn) return Image.network(photo.url!, fit: fit, errorBuilder: broken);
  return FutureBuilder<Uint8List>(
    future: _ownPhoto(data, photo.path!),
    builder: (context, s) => s.hasData && s.data!.isNotEmpty
        ? Image.memory(s.data!, fit: fit, errorBuilder: broken)
        : s.connectionState == ConnectionState.done
            ? const Center(child: Icon(Icons.broken_image_outlined, color: NaniniColors.muted))
            : const Center(child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))),
  );
}

/// The small photo next to a target; none yet: a camera to add one.
class _Thumb extends StatelessWidget {
  const _Thumb({super.key, required this.data, required this.photo, required this.onTap});
  final ProductionData data;
  final TargetPhoto? photo;
  final ValueChanged<TargetPhoto?> onTap;

  @override
  Widget build(BuildContext context) => InkWell(
        onTap: () => onTap(photo),
        borderRadius: BorderRadius.circular(8),
        child: Container(
          width: 72,
          height: 56,
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(borderRadius: BorderRadius.circular(8), border: Border.all(color: NaniniColors.line)),
          child: photo == null
              ? const Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                  Icon(Icons.add_a_photo_outlined, color: NaniniColors.muted, size: 20),
                  Text('Add photo', style: TextStyle(fontSize: 10, color: NaniniColors.muted)),
                ])
              : _image(data, photo!),
        ),
      );
}

/// [photo] big, with who took it; or, with none, a button to add our own.
Future<void> showTargetPhoto(BuildContext context, ProductionData data, {required String crop, required String target, TargetPhoto? photo}) => showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('$target on $crop'),
        content: SizedBox(
          width: 560,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (photo != null) ...[
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 420),
                child: InteractiveViewer(maxScale: 6, child: _image(data, photo, fit: BoxFit.contain)),
              ),
              const SizedBox(height: 8),
              Text(
                photo.isOwn
                    ? 'Our own photo'
                    : [
                        if (photo.cropKey.isEmpty) 'Not on $crop itself: the same target on another crop or on its own.',
                        if ((photo.credit ?? '').isNotEmpty) 'Photo: ${photo.credit} (Wikimedia Commons)' else 'Photo: Wikimedia Commons',
                      ].join('\n'),
                style: const TextStyle(color: NaniniColors.muted, fontSize: 12),
              ),
            ] else
              const Text('No photo yet. Add our own: a clear photo of what it does to the plant.', style: TextStyle(color: NaniniColors.muted)),
          ]),
        ),
        actions: [
          OutlinedButton.icon(
            key: const Key('rec_photo_add'),
            icon: const Icon(Icons.add_a_photo_outlined),
            label: Text(photo == null ? 'Add our photo' : 'Replace with our photo'),
            onPressed: () async {
              Navigator.pop(ctx);
              await addTargetPhoto(context, data, crop: crop, target: target);
            },
          ),
          FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close')),
        ],
      ),
    );

/// Picks a photo (jpg or png) and keeps it as our own for [target] on [crop].
Future<void> addTargetPhoto(BuildContext context, ProductionData data, {required String crop, required String target}) async {
  final picked = await FilePicker.platform.pickFiles(type: FileType.custom, allowedExtensions: const ['jpg', 'jpeg', 'png'], withData: true);
  final f = picked?.files.firstOrNull;
  if (f == null || !context.mounted) return;
  if (f.bytes == null) return showProblem(context, 'Could not read that photo -- try again.');
  if (f.size > 10 * 1024 * 1024) return showProblem(context, 'That photo is over 10 MB.');
  final ext = f.name.toLowerCase().endsWith('.png') ? 'png' : 'jpg';
  final ok = await trySave(context, () => data.repo.addTargetPhoto(finderKey(crop), finderKey(target), f.bytes!, ext));
  if (ok && context.mounted) showToast(context, 'Photo added for $target on $crop');
}
