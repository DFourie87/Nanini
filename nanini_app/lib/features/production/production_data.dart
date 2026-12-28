import 'dart:async';

import 'package:flutter/foundation.dart';

import '../employees/employees_models.dart';
import '../employees/employees_repository.dart';
import 'production_models.dart';
import 'production_repository.dart';

/// Everything Production shows, kept live while it's open.
class ProductionData extends ChangeNotifier {
  ProductionData({ProductionRepository? repo, EmployeesRepository? employees, bool listen = true})
      : repo = repo ?? ProductionRepository(),
        _employeesRepo = employees ?? EmployeesRepository() {
    if (listen) _listen();
  }

  final ProductionRepository repo;
  final EmployeesRepository _employeesRepo;
  final _subs = <StreamSubscription<dynamic>>[];

  List<Farm> farms = [];
  List<Employee> employees = [];
  List<ProductionBlock> blocks = [];
  List<Planting> plantings = [];
  List<AgroProduct> products = [];
  List<StockMove> moves = [];
  List<AgroApplication> _apps = [];
  List<AppProduct> _lines = [];
  List<AgroApplication> applications = [];
  List<AgroInstruction> instructions = [];

  /// The buyers' spray guides (docs/sql/production_spray_guide.sql).
  List<SprayGuideLine> sprayGuide = [];

  /// The kept copies of the crops' spray reports
  /// (docs/sql/production_spray_reports.sql).
  List<SprayReportCopy> sprayReports = [];

  /// Quotations and orders (docs/sql/production_orders.sql).
  List<AgroOrder> orders = [];

  /// What each label registers the chemical for (docs/sql/production_label_uses.sql).
  List<LabelUse> labelUses = [];

  /// Photos of what the targets do to the crops
  /// (docs/sql/production_target_photos.sql).
  List<TargetPhoto> targetPhotos = [];
  Object? error;
  bool loaded = false;

  void _listen() {
    _employeesRepo.fetchFarms().then((f) {
      farms = f;
      notifyListeners();
    }).catchError((Object e) => _fail(e));
    void on<T>(Stream<T> s, void Function(T) set) {
      _subs.add(s.listen((v) {
        set(v);
        loaded = true;
        error = null;
        notifyListeners();
      }, onError: _fail));
    }

    on(_employeesRepo.watchEmployees(), (v) => employees = v);
    on(repo.watchBlocks(), (v) => blocks = v);
    on(repo.watchPlantings(), (v) => plantings = v);
    on(repo.watchProducts(), (v) => products = v);
    on(repo.watchMoves(), (v) => moves = v);
    on(repo.watchApplications(), (v) {
      _apps = v;
      applications = withLines(_apps, _lines);
    });
    // Until docs/sql/production_instructions.sql is run there is no table:
    // no instructions, and the rest still works.
    _subs.add(repo.watchInstructions().listen((v) {
      instructions = v;
      notifyListeners();
    }, onError: (Object _) {}));
    // No table until docs/sql/production_spray_guide.sql is run: no guide.
    _subs.add(repo.watchSprayGuide().listen((v) {
      sprayGuide = v;
      notifyListeners();
    }, onError: (Object _) {}));
    _subs.add(repo.watchLabelUses().listen((v) {
      labelUses = v;
      notifyListeners();
    }, onError: (Object _) {}));
    // No table until docs/sql/production_target_photos.sql is run: no photos.
    _subs.add(repo.watchTargetPhotos().listen((v) {
      targetPhotos = v;
      notifyListeners();
    }, onError: (Object _) {}));
    _subs.add(repo.watchOrders().listen((v) {
      orders = v;
      notifyListeners();
    }, onError: (Object _) {}));
    _subs.add(repo.watchSprayReports().listen((v) {
      sprayReports = v;
      notifyListeners();
    }, onError: (Object _) {}));
    on(repo.watchApplicationProducts(), (v) {
      _lines = v;
      applications = withLines(_apps, _lines);
    });
  }

  void _fail(Object e) {
    error = e;
    notifyListeners();
  }

  /// For tests: the data as given.
  void set({
    List<Farm>? farms,
    List<Employee>? employees,
    List<ProductionBlock>? blocks,
    List<Planting>? plantings,
    List<AgroProduct>? products,
    List<StockMove>? moves,
    List<AgroApplication>? applications,
    List<AgroInstruction>? instructions,
    List<SprayGuideLine>? sprayGuide,
    List<SprayReportCopy>? sprayReports,
    List<AgroOrder>? orders,
    List<LabelUse>? labelUses,
    List<TargetPhoto>? targetPhotos,
  }) {
    this.farms = farms ?? this.farms;
    this.employees = employees ?? this.employees;
    this.blocks = blocks ?? this.blocks;
    this.plantings = plantings ?? this.plantings;
    this.products = products ?? this.products;
    this.moves = moves ?? this.moves;
    this.applications = applications ?? this.applications;
    this.instructions = instructions ?? this.instructions;
    this.sprayGuide = sprayGuide ?? this.sprayGuide;
    this.sprayReports = sprayReports ?? this.sprayReports;
    this.orders = orders ?? this.orders;
    this.labelUses = labelUses ?? this.labelUses;
    this.targetPhotos = targetPhotos ?? this.targetPhotos;
    loaded = true;
    notifyListeners();
  }

  List<ProductionBlock> blocksOf(String farmId) => blocks.where((b) => b.farmId == farmId && b.active).toList();
  ProductionBlock? block(String? id) => blocks.where((b) => b.id == id).firstOrNull;
  Planting? planting(String? id) => plantings.where((p) => p.id == id).firstOrNull;
  List<Planting> plantingsOf(String blockId) =>
      plantings.where((p) => p.blockId == blockId).toList()..sort((a, b) => (b.plantedOn ?? '9999').compareTo(a.plantedOn ?? '9999'));
  List<AgroApplication> applicationsOf(String blockId) =>
      applications.where((a) => a.blockId == blockId).toList()..sort((a, b) => b.date.compareTo(a.date));
  Map<String, AgroProduct> get productsById => {for (final p in products) p.id: p};
  Map<String, String> get blockNames => {for (final b in blocks) b.id: b.name};

  /// The farm's people (who applied it), name order.
  List<Employee> peopleOf(String farmId) {
    final today = DateTime.now().toIso8601String().substring(0, 10);
    final out = employees.where((e) => e.farmId == farmId && !e.hasLeftBy(today)).toList();
    out.sort((a, b) => a.displayName.toLowerCase().compareTo(b.displayName.toLowerCase()));
    return out;
  }

  @override
  void dispose() {
    for (final s in _subs) {
      s.cancel();
    }
    super.dispose();
  }
}

/// Limpopodraai's pivots broadcast with the Vicon RO-M: per fertilizer of
/// [a], the loads for each half (null loads: no bag size in its name).
/// Null when it doesn't apply.
List<(AgroProduct, PivotLoads?)>? pivotPlan(ProductionData data, AgroApplication a) {
  if (a.kind != 'fertilizer' || a.method != 'Broadcast' || a.equipment != kViconRoM) return null;
  final farm = data.farms.where((f) => f.id == a.farmId).firstOrNull;
  if (!(farm?.name ?? '').toLowerCase().contains('limpopodraai')) return null;
  final block = data.block(a.blockId);
  if (block == null || !isPivot(block)) return null;
  return [
    for (final l in a.products)
      if (data.productsById[l.productId] case final p?) (p, pivotLoads(l.quantity, p.bagKg)),
  ];
}

/// What [a] went on (its planting's crop), for the withholding period.
String? cropOf(ProductionData data, AgroApplication a) => data.planting(a.plantingId)?.crop;
