import 'dart:typed_data';

import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

import '../../core/live_rows.dart';
import '../../core/supabase_client.dart';
import '../capture/capture_models.dart';
import 'production_models.dart';

/// Hub > Production (docs/sql/production.sql).
class ProductionRepository {
  Stream<List<ProductionBlock>> watchBlocks() =>
      watchAllRows('production_blocks', orderBy: 'name').map((r) => r.map(ProductionBlock.fromJson).toList());

  Stream<List<Planting>> watchPlantings() =>
      watchAllRows('production_plantings', orderBy: 'planted_on').map((r) => r.map(Planting.fromJson).toList());

  Stream<List<AgroProduct>> watchProducts() =>
      watchAllRows('agro_products', orderBy: 'name').map((r) => r.map(AgroProduct.fromJson).toList());

  Stream<List<StockMove>> watchMoves() =>
      watchAllRows('agro_stock_moves', orderBy: 'move_date').map((r) => r.map(StockMove.fromJson).toList());

  Stream<List<AgroApplication>> watchApplications() =>
      watchAllRows('agro_applications', orderBy: 'applied_on').map((r) => r.map(AgroApplication.fromJson).toList());

  /// docs/sql/production_instructions.sql.
  Stream<List<AgroInstruction>> watchInstructions() =>
      watchAllRows('agro_instructions', orderBy: 'planned_on').map((r) => r.map(AgroInstruction.fromJson).toList());

  Stream<List<LabelUse>> watchLabelUses() => watchAllRows('agro_label_uses', orderBy: 'sort').map((r) => r.map(LabelUse.fromJson).toList());

  /// docs/sql/production_target_photos.sql.
  Stream<List<TargetPhoto>> watchTargetPhotos() =>
      watchAllRows('agro_target_photos', orderBy: 'created_at').map((r) => r.map(TargetPhoto.fromJson).toList());

  static const targetPhotoBucket = 'agro-target-photos';

  /// Keeps [photo] (a jpg or png) as our own photo of [targetKey] on [cropKey].
  Future<void> addTargetPhoto(String cropKey, String targetKey, Uint8List photo, String ext) async {
    final path = '$cropKey/$targetKey/${const Uuid().v4()}.$ext';
    await sb.storage.from(targetPhotoBucket).uploadBinary(path, photo, fileOptions: FileOptions(contentType: ext == 'png' ? 'image/png' : 'image/jpeg'));
    try {
      await sb.from('agro_target_photos').insert({'crop_key': cropKey, 'target_key': targetKey, 'path': path});
    } catch (_) {
      await sb.storage.from(targetPhotoBucket).remove([path]);
      rethrow;
    }
  }

  Future<Uint8List> downloadTargetPhoto(String path) => sb.storage.from(targetPhotoBucket).download(path);

  Stream<List<AgroOrder>> watchOrders() => watchAllRows('agro_orders', orderBy: 'made_on').map((r) => r.map(AgroOrder.fromJson).toList());

  /// Saves [o]: new (no id) -> its id and number.
  Future<AgroOrder> saveOrder(AgroOrder o) async {
    if (o.id.isEmpty) return AgroOrder.fromJson(await sb.from('agro_orders').insert(o.toRow()).select().single());
    await sb.from('agro_orders').update(o.toRow()).eq('id', o.id);
    return o;
  }

  Future<void> deleteOrder(String id) => sb.from('agro_orders').delete().eq('id', id);

  static const sprayReportBucket = 'spray-reports';

  Stream<List<SprayReportCopy>> watchSprayReports() =>
      watchAllRows('agro_spray_reports', orderBy: 'period_to').map((r) => r.map(SprayReportCopy.fromJson).toList());

  /// Keeps [pdf] as a copy of a crop's spray report ([c] without its path).
  Future<void> keepSprayReport(SprayReportCopy c, Uint8List pdf) async {
    final path = '${c.plantingId ?? c.blockId ?? c.farmId}/${const Uuid().v4()}.pdf';
    await sb.storage.from(sprayReportBucket).uploadBinary(path, pdf, fileOptions: const FileOptions(contentType: 'application/pdf'));
    await sb.from('agro_spray_reports').insert({...c.toRow(), 'path': path});
  }

  Future<Uint8List> downloadSprayReport(String path) => sb.storage.from(sprayReportBucket).download(path);

  Stream<List<SprayGuideLine>> watchSprayGuide() =>
      watchAllRows('agro_spray_guide', orderBy: 'sort').map((r) => r.map(SprayGuideLine.fromJson).toList());

  Future<void> saveInstruction(AgroInstruction i) async {
    if (i.id.isEmpty) {
      await sb.from('agro_instructions').insert(i.toRow());
    } else {
      await sb.from('agro_instructions').update(i.toRow()).eq('id', i.id);
    }
  }

  Future<void> deleteInstruction(String id) => sb.from('agro_instructions').delete().eq('id', id);

  Stream<List<AppProduct>> watchApplicationProducts() =>
      watchAllRows('agro_application_products', orderBy: 'application_id').map((r) => r.map(AppProduct.fromJson).toList());

  Future<String> saveBlock(ProductionBlock b) async {
    if (b.id.isEmpty) {
      final row = await sb.from('production_blocks').insert(b.toRow()).select('id').single();
      return row['id'] as String;
    }
    await sb.from('production_blocks').update(b.toRow()).eq('id', b.id);
    return b.id;
  }

  /// Removes a block with its plantings and applications.
  Future<void> deleteBlock(String id) => sb.from('production_blocks').delete().eq('id', id);

  Future<void> savePlanting(Planting p) =>
      p.id.isEmpty ? sb.from('production_plantings').insert(p.toRow()) : sb.from('production_plantings').update(p.toRow()).eq('id', p.id);

  Future<void> deletePlanting(String id) => sb.from('production_plantings').delete().eq('id', id);

  Future<void> saveProduct(AgroProduct p) =>
      p.id.isEmpty ? sb.from('agro_products').insert(p.toRow()) : sb.from('agro_products').update(p.toRow()).eq('id', p.id);

  /// The chemicals' labels (docs/sql/production_labels.sql).
  static const labelBucket = 'agro-labels';

  /// Uploads [pdf] as [p]'s label (replacing the one it had).
  Future<void> uploadLabel(AgroProduct p, Uint8List pdf, String fileName) async {
    final path = '${p.id}/${const Uuid().v4()}.pdf';
    await sb.storage.from(labelBucket).uploadBinary(path, pdf, fileOptions: const FileOptions(contentType: 'application/pdf'));
    try {
      await sb.from('agro_products').update({'label_path': path, 'label_name': fileName}).eq('id', p.id);
    } catch (_) {
      await sb.storage.from(labelBucket).remove([path]);
      rethrow;
    }
    if (p.hasLabel) {
      try {
        await sb.storage.from(labelBucket).remove([p.labelPath!]);
      } catch (_) {
        // The old file stays behind: harmless.
      }
    }
  }

  Future<Uint8List> downloadLabel(String path) => sb.storage.from(labelBucket).download(path);

  Future<void> saveMove(StockMove m) =>
      m.id.isEmpty ? sb.from('agro_stock_moves').insert(m.toRow()) : sb.from('agro_stock_moves').update(m.toRow()).eq('id', m.id);

  Future<void> deleteMove(String id) => sb.from('agro_stock_moves').delete().eq('id', id);

  /// Saves an application and its products (a change replaces its products).
  /// A new one whose products can't be saved is taken out again.
  Future<String> saveApplication(AgroApplication a) async {
    final isNew = a.id.isEmpty;
    final id = isNew
        ? (await sb.from('agro_applications').insert(a.toRow()).select('id').single())['id'] as String
        : a.id;
    try {
      if (!isNew) {
        await sb.from('agro_applications').update(a.toRow()).eq('id', id);
        await sb.from('agro_application_products').delete().eq('application_id', id);
      }
      if (a.products.isNotEmpty) {
        await sb.from('agro_application_products').insert([for (final l in a.products) l.toRow(id)]);
      }
    } catch (_) {
      if (isNew) await sb.from('agro_applications').delete().eq('id', id);
      rethrow;
    }
    return id;
  }

  Future<void> deleteApplication(String id) => sb.from('agro_applications').delete().eq('id', id);
}

/// A spray or fertilizer application from a phone (CaptureModule.spray /
/// fertilizer) as an application, ready to save: the block's area, what is
/// planted in it now, and each product's rate per hectare.
AgroApplication applicationFromCapture(CaptureEntry e, {required List<ProductionBlock> blocks, required List<Planting> plantings, required List<AgroProduct> products}) {
  final p = e.payload;
  final block = blocks.where((b) => b.id == p['block_id']).firstOrNull;
  if (block == null) throw StateError('The field / block on this entry is no longer in Production.');
  final area = block.area;
  final water = (p['water_l'] as num?)?.toDouble();
  final unitOf = {for (final x in products) x.id: x.unit};
  return AgroApplication(
    id: '',
    kind: e.module == CaptureModule.spray ? 'spray' : 'fertilizer',
    farmId: block.farmId,
    blockId: block.id,
    plantingId: (p['planting_id'] as String?) ?? currentPlanting(block.id, plantings)?.id,
    date: p['date'] as String,
    startTime: p['start_time'] as String?,
    endTime: p['end_time'] as String?,
    areaHa: area,
    target: p['target'] as String?,
    operatorId: p['employee_id'] as String?,
    operatorName: p['employee_name'] as String?,
    equipment: p['equipment'] as String?,
    recommendedBy: p['recommended_by'] as String?,
    waterL: water,
    method: p['method'] as String?,
    safetyWear: p['safety_wear'] as String?,
    notes: 'Captured on ${e.deviceName ?? 'phone'}',
    captureEntryId: e.id,
    products: [
      for (final l in (p['products'] as List?) ?? const [])
        if (l is Map && unitOf.containsKey(l['product_id']))
          () {
            final q = (l['quantity'] as num).toDouble();
            final rate = applicationRate(q, unitOf[l['product_id']]!, area: area);
            return AppProduct(productId: l['product_id'] as String, quantity: q, rate: rate?.$1, rateUnit: rate?.$2);
          }(),
    ],
  );
}
