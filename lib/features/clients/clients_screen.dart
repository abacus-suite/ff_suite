import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../core/format.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

import '../../core/geo.dart';
import '../../core/services.dart';
import '../../core/theme.dart';
import '../../widgets/common.dart';
import '../../widgets/map.dart';
import '../../widgets/map_clusters.dart';
import '../../widgets/sdk_map.dart';
import '../../widgets/member_picker.dart';
import '../beat/create_beat_screen.dart' show outletArea, territoryLabel;
import 'client_detail_screen.dart';
import '../../widgets/skeleton.dart';

/// Contacts with search, category chips, "nearby" sorting and a map.
/// In [pickMode] tapping a contact returns it to the caller.
class ClientsScreen extends StatefulWidget {
  const ClientsScreen({
    super.key,
    this.pickMode = false,
    this.embedded = false,
    this.categoryType,
    this.title,
    this.onPick,
    this.excludeLeads = false,
    this.onboardedOnly = false,
    this.allowedCategoryIds,
    this.taskCode,
  });

  /// Outlets and distributors only: a PO, payment or marketing supply is never for a lead.
  final bool excludeLeads;
  final bool onboardedOnly;
  final List<int>? allowedCategoryIds;
  final String? taskCode;

  final bool pickMode;
  final bool embedded;
  final String? categoryType;
  final String? title;

  /// What to do with a contact the moment it is chosen, before this screen closes.
  /// Returns what to hand back, or null to stay and let them choose again. It runs
  /// here so that any question it asks - an offsite check-in, say - is asked over
  /// the list they chose from, not over whatever was underneath.
  final Future<Map<String, dynamic>?> Function(BuildContext context, Map<String, dynamic> client)? onPick;

  @override
  State<ClientsScreen> createState() => _ClientsScreenState();
}

class _ClientsScreenState extends State<ClientsScreen> {
  bool get _isOutletOnly => widget.categoryType == 'outlet';
  final _search = TextEditingController();
  Timer? _debounce;
  // The full list first: 'Nearby' hides anybody further than 25 km.
  bool _nearby = false;
  bool _showMap = false;
  bool _loading = true;
  String? _error;
  List<Map<String, dynamic>> _clients = [];
  List<Map<String, dynamic>> _categories = [];
  int? _categoryId;
  bool _neverVisited = false;
  String _kind = 'all';
  int? _territoryId;

  /// An area inside the chosen territory (the outlet's area, else its city).
  String? _area;
  final Set<int> _beatIds = {};
  int? _areaId;
  String _group = 'none';
  List<Map<String, dynamic>> _rawTerritories = [];
  List<Map<String, dynamic>> _rawBeats = [];

  /// The territories and beats of the filter: with "Only me" the person's own; the team's ("other") come with
  /// "Me + team" or a teammate.
  List<Map<String, dynamic>> get _territories =>
      _teamView ? _rawTerritories : _rawTerritories.where((t) => t['kind'] != 'other').toList();
  List<Map<String, dynamic>> get _beats {
    if (_teamView) return _rawBeats;
    final team = {for (final t in _rawTerritories) if (t['kind'] == 'other') t['id']};
    return _rawBeats.where((b) => !team.contains(b['territory_id'])).toList();
  }
  int _total = 0;
  bool _loadingMore = false;
  final ScrollController _scroll = ScrollController();

  /// Groups opened by tapping their header; when grouping is on, every group starts closed.
  final Set<String> _openGroups = {};
  bool _listsAsked = false;
  Map<String, dynamic> _counts = const {};
  String _sort = 'latest';
  LatLng? _me;
  String _member = 'me';

  bool get _isManagerInManagerMode =>
      (Services.auth.profile?.isManager ?? false) && Services.managerMode.value;

  /// What the picker says: "Only me" is the person's own territories (employee mode opens on it), "Me + team" or one
  /// teammate brings the team's.
  String get _effectiveMember => _isManagerInManagerMode ? _member : 'me';
  bool get _teamView => _isManagerInManagerMode && _member != 'me';
  final MapController _mapController = MapController();
  double _zoom = 12;

  /// Every located contact, as points. The list is paged; the map is not, or
  /// it would be a map of the first page rather than of the customers.
  List<Map<String, dynamic>> _points = [];
  bool _pointsLoading = false;

  /// Where the map is looking, so only what is on screen has to be grouped.
  MapView? _view;

  /// Where to put the map next, when a tap on a bubble asks for a closer look.
  LatLng? _centre;

  /// The last grouping, kept until the zoom step or the view really changes:
  /// regrouping nine thousand points on every frame of a pinch is what made
  /// the map crawl.
  List<MapCluster> _clusters = const [];
  String _clusterKey = '';

  String get _clientLabel => Services.auth.profile!.label('client', 'Client');

  @override
  void initState() {
    super.initState();
    Services.managerMode.addListener(_onManagerModeChanged);
    // A manager in manager mode opens on the whole team; in employee mode it is only their own territories.
    if (_isManagerInManagerMode) _member = 'team';
    if (widget.categoryType != null) {
      _kind = widget.categoryType!;
    }
    _loadCategories();
    _loadFilterLists();
    _scroll.addListener(() {
      if (_scroll.hasClients && _scroll.position.pixels > _scroll.position.maxScrollExtent - 700) _loadMore();
    });
    _load();
  }

  void _onManagerModeChanged() {
    if (!mounted) return;
    setState(() {
      _member = _isManagerInManagerMode ? 'team' : 'me';
      _openGroups.clear();
    });
    _load();
  }

  @override
  void dispose() {
    Services.managerMode.removeListener(_onManagerModeChanged);
    _debounce?.cancel();
    _mapController.dispose();
    _scroll.dispose();
    _search.dispose();
    super.dispose();
  }

  /// The map's own fetch: id, name and a coordinate, for everything visible.
  Future<void> _loadPoints() async {
    if (_pointsLoading) return;
    setState(() => _pointsLoading = true);
    try {
      final query = <String, dynamic>{};
      final q = _search.text.trim();
      if (q.isNotEmpty) query['q'] = q;
      if (_categoryId != null) query['category_id'] = _categoryId;
      if (_neverVisited) query['never_visited'] = 1;
      query['member'] = _effectiveMember;
      final catType = widget.categoryType ?? (_kind != 'all' && _kind != 'never' ? _kind : null);
      if (catType != null) {
        query['category_type'] = catType;
      }
      if (widget.excludeLeads) query['exclude_leads'] = 1;
      if (widget.onboardedOnly) query['onboarded_only'] = 1;
      if (widget.taskCode != null) query['task_code'] = widget.taskCode;
      if (widget.allowedCategoryIds != null && widget.allowedCategoryIds!.isNotEmpty) {
        query['category_ids'] = widget.allowedCategoryIds!.join(',');
      }
      final data = await Services.api.get('/api/v1/clients/map', query: query) as Map<String, dynamic>;
      if (!mounted) return;
      setState(() {
        _points = ((data['points'] as List?) ?? []).cast<Map<String, dynamic>>();
        _clusterKey = '';
      });
    } catch (e) {
      if (mounted) showProblem(context, e.toString());
    } finally {
      if (mounted) setState(() => _pointsLoading = false);
    }
  }

  Future<void> _loadCategories() async {
    try {
      final list = await Services.api.get('/api/v1/contact-categories') as List;
      if (mounted) {
        var casted = list.cast<Map<String, dynamic>>();
        if (_isOutletOnly || widget.excludeLeads) {
          casted = casted.where((c) {
            final t = '${c['type'] ?? c['category_type'] ?? ''}'.toLowerCase();
            final name = '${c['name'] ?? ''}'.toLowerCase();
            if (t == 'lead' || name.contains('lead')) return false;
            if (_isOutletOnly && (t == 'distributor' || name.contains('distributor'))) return false;
            return true;
          }).toList();
        }
        if (widget.allowedCategoryIds != null && widget.allowedCategoryIds!.isNotEmpty) {
          final allowed = widget.allowedCategoryIds!.toSet();
          casted = casted.where((c) => allowed.contains(c['id'])).toList();
        }
        setState(() => _categories = casted);
      }
    } catch (_) {
      // Chips are optional.
    }
  }

  /// One page of the list, with whatever filters are on.
  Future<Map<String, dynamic>> _fetch({int offset = 0}) async {
    final query = <String, dynamic>{'limit': 100, if (offset > 0) 'offset': offset};
    final q = _search.text.trim();
    if (q.isNotEmpty) query['q'] = q;
    if (_categoryId != null) query['category_id'] = _categoryId;
    if (_neverVisited) query['never_visited'] = 1;
    if (_territoryId != null) query['territory_id'] = _territoryId;
    if (_areaId != null) {
      query['area_id'] = _areaId;
    } else if (_area != null) {
      query['area'] = _area;
    }
    if (_beatIds.isNotEmpty) query['beat_ids'] = _beatIds.join(',');
    query['member'] = _effectiveMember;
    final catType = widget.categoryType ?? (_kind != 'all' && _kind != 'never' ? _kind : null);
    if (catType != null) {
      query['category_type'] = catType;
    }
    if (widget.excludeLeads) query['exclude_leads'] = 1;
    if (widget.onboardedOnly) query['onboarded_only'] = 1;
    if (widget.taskCode != null) query['task_code'] = widget.taskCode;
    if (widget.allowedCategoryIds != null && widget.allowedCategoryIds!.isNotEmpty) {
      query['category_ids'] = widget.allowedCategoryIds!.join(',');
    }
    if (_nearby) {
      // Never leave the list spinning on a slow GPS fix: fall back to the last known place.
      final pos = await currentPosition(recentOk: true)
          .timeout(const Duration(seconds: 12))
          .catchError((_) async => (await lastKnownPosition())!);
      _me = LatLng(pos.latitude, pos.longitude);
      query.addAll({'lat': pos.latitude, 'lng': pos.longitude, 'radius_km': 25});
    }
    return await Services.api.get('/api/v1/clients', query: query) as Map<String, dynamic>;
  }

  Future<void> _load() async {
    // A team member's territory or beat chosen in Manager Mode does not carry into employee mode.
    if (_territoryId != null && _rawTerritories.isNotEmpty && !_territories.any((t) => t['id'] == _territoryId)) {
      _territoryId = null;
      _areaId = null;
      _area = null;
    }
    _beatIds.removeWhere((id) => !_beats.any((b) => b['id'] == id) && _rawBeats.isNotEmpty);
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final data = await _fetch();
      if (!mounted) return;
      setState(() {
        _clients = (data['clients'] as List).cast<Map<String, dynamic>>();
        _total = data['total'] as int;
        _counts = (data['counts'] as Map?)?.cast<String, dynamic>() ?? const {};
        _sortClients();
      });
      // The map shows the same filter, so its points are refetched with the list.
      if (_showMap) unawaited(_loadPoints());
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  /// The next hundred, when the list is scrolled near its end.
  Future<void> _loadMore() async {
    if (_loading || _loadingMore || _clients.length >= _total) return;
    setState(() => _loadingMore = true);
    try {
      final data = await _fetch(offset: _clients.length);
      if (!mounted) return;
      final more = (data['clients'] as List).cast<Map<String, dynamic>>();
      final have = _clients.map((c) => c['id']).toSet();
      setState(() {
        _clients = [..._clients, ...more.where((c) => !have.contains(c['id']))];
        _total = data['total'] as int;
        _sortClients();
      });
    } catch (_) {
      // The next scroll tries again.
    } finally {
      if (mounted) setState(() => _loadingMore = false);
    }
  }

  void _onSearch(String _) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 400), _load);
  }

  /// Hands the chosen contact back, after whatever has to happen to it first.
  Future<void> _choose(Map<String, dynamic> client) async {
    if (_isOutletOnly) {
      final cat = '${client['category_type'] ?? ''}'.toLowerCase();
      if (cat == 'distributor' || cat == 'lead') {
        showSnack(context, 'Please choose an outlet, not a $cat');
        return;
      }
    }
    final handler = widget.onPick;
    if (handler == null) {
      Navigator.of(context).pop(client);
      return;
    }
    final result = await handler(context, client);
    if (result != null && mounted) Navigator.of(context).pop(result);
  }

  /// A map point holds only an id and a name, so it is opened by id.
  Future<void> _openPoint(Map<String, dynamic> point) async {
    if (widget.pickMode) {
      // A pin carries only an id and a name; what follows needs the whole contact.
      try {
        final full = await Services.api.get('/api/v1/clients/${point['id']}') as Map<String, dynamic>;
        if (mounted) await _choose(full);
      } catch (_) {
        if (mounted) await _choose(point);
      }
      return;
    }
    await Navigator.of(context)
        .push(MaterialPageRoute(builder: (_) => ClientDetailScreen(clientId: point['id'] as int)));
    _load();
  }

  Future<void> _open(Map<String, dynamic> client) async {
    if (widget.pickMode) {
      await _choose(client);
      return;
    }
    await Navigator.of(context)
        .push(MaterialPageRoute(builder: (_) => ClientDetailScreen(clientId: client['id'] as int)));
    _load();
  }

  /// Newest first, nearest first, or by name.
  void _sortClients() {
    switch (_sort) {
      case 'name':
        _clients.sort((a, b) => '${a['name']}'.toLowerCase().compareTo('${b['name']}'.toLowerCase()));
      case 'nearest':
        _clients.sort((a, b) =>
            ((a['distance_m'] as num?) ?? 1 << 30).compareTo((b['distance_m'] as num?) ?? 1 << 30));
      case 'visited':
        _clients.sort((a, b) =>
            ((a['days_since_visit'] as num?) ?? 1 << 30).compareTo((b['days_since_visit'] as num?) ?? 1 << 30));
      default:
        _clients.sort((a, b) => (b['id'] as int).compareTo(a['id'] as int));
    }
  }

  int _countFor(int? categoryId) {
    final rows = ((_counts['categories'] as List?) ?? []).cast<Map<String, dynamic>>();
    if (categoryId == null) return ((_counts['total'] as num?) ?? _total).toInt();
    final row = rows.where((r) => r['id'] == categoryId).firstOrNull;
    return ((row?['count'] as num?) ?? 0).toInt();
  }

  IconData _categoryIcon(String? type) => switch (type) {
        'outlet' => Icons.storefront_rounded,
        'distributor' => Icons.local_shipping_rounded,
        'customer' => Icons.person_rounded,
        _ => Icons.grid_view_rounded,
      };

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            _header(),
            _countsCard(),
            _searchBox(),
            if (_loading) const LinearProgressIndicator(minHeight: 2),
            if (_error != null) Padding(padding: const EdgeInsets.all(12), child: Text(_error!)),
            Expanded(child: _showMap ? _map() : _list()),
          ],
        ),
      ),
    );
  }

  Widget _header() {
    final toggle = Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: AppColors.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _viewButton(Icons.format_list_bulleted_rounded, 'List', !_showMap,
              () => setState(() => _showMap = false)),
          _viewButton(Icons.map_rounded, 'Map', _showMap, () {
            setState(() => _showMap = true);
            if (_points.isEmpty) _loadPoints();
          }),
        ],
      ),
    );
    // Manager mode: All (me and my team), Me, My Team (without me), or one person.
    final picker = _isManagerInManagerMode ? _memberFilters() : null;
    final titleText = widget.title ?? (widget.pickMode
        ? (_isOutletOnly ? 'Choose Outlet' : 'Choose $_clientLabel')
        : '${_clientLabel}s');
    final subtitleText = widget.pickMode
        ? (_isOutletOnly ? 'Pick the outlet' : 'Pick who this is for')
        : 'Manage your customers and outlets';
    final title = GestureDetector(
      onLongPress: _showRuleDebug,
      child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(titleText,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w900, color: AppColors.text)),
        Text(subtitleText,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 12.5, color: AppColors.muted)),
      ],
    ));
    final back = !widget.embedded && Navigator.of(context).canPop();
    if (widget.embedded) {
      // The tab has the whole width: title, then the list or map switch and the person picker.
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 6, 12, 8),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [Expanded(child: title), toggle]),
          if (picker != null) Padding(padding: const EdgeInsets.only(top: 8), child: picker),
        ]),
      );
    }
    // A page with a back arrow: back, title, then the list or map switch on the right.
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 6, 12, 8),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          if (back)
            IconButton(onPressed: () => Navigator.of(context).pop(), icon: const Icon(Icons.arrow_back_rounded))
          else
            const SizedBox(width: 8),
          Expanded(child: title),
          const SizedBox(width: 6),
          toggle,
        ]),
        if (picker != null)
          Padding(
            padding: const EdgeInsets.only(left: 8, top: 8),
            child: Align(alignment: Alignment.centerLeft, child: picker),
          ),
      ]),
    );
  }

  Widget _memberFilters() {
    void choose(String value) {
      if (value == _member) return;
      setState(() {
        _member = value;
        _openGroups.clear();
      });
      _load();
    }

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(children: [
        for (final (value, label) in const [('team', 'All'), ('me', 'Me'), ('myteam', 'My Team')])
          Padding(
            padding: const EdgeInsets.only(right: 6),
            child: ChoiceChip(
              label: Text(label, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12.5)),
              selected: _member == value,
              visualDensity: VisualDensity.compact,
              onSelected: (_) => choose(value),
            ),
          ),
        MemberPicker(value: _member, dense: true, idleLabel: 'Person', onChanged: choose),
      ]),
    );
  }

  Widget _searchBox() {
    final box = BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(16),
      border: Border.all(color: AppColors.border),
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 2, 16, 8),
      child: Row(children: [
        Expanded(
          child: Container(
            decoration: box,
            child: TextField(
              controller: _search,
              onChanged: _onSearch,
              decoration: InputDecoration(
                prefixIcon: const Icon(Icons.search_rounded, color: AppColors.muted),
                hintText: 'Search name, code...',
                border: InputBorder.none,
                focusedBorder: InputBorder.none,
                enabledBorder: InputBorder.none,
                contentPadding: const EdgeInsets.symmetric(vertical: 14),
                suffixIcon: _search.text.isEmpty
                    ? null
                    : IconButton(
                        icon: const Icon(Icons.close_rounded, size: 18),
                        onPressed: () {
                          _search.clear();
                          _load();
                        },
                      ),
              ),
            ),
          ),
        ),
        const SizedBox(width: 10),
        _territoryButton(box),
      ]),
    );
  }

  Map<String, dynamic>? get _territory => _territories.where((t) => t['id'] == _territoryId).firstOrNull;

  /// The filter beside the search: Territory, with Area inside (and beat / group by below them).
  Widget _territoryButton(BoxDecoration box) {
    final on = _territoryId != null || _area != null || _beatIds.isNotEmpty || _group != 'none';
    final label = _area ?? (_territory == null ? 'Territory' : '${_territory!['name']}');
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: _openFilterSheet,
        child: Container(
          height: 50,
          constraints: const BoxConstraints(minWidth: 112, maxWidth: 150),
          padding: const EdgeInsets.only(left: 12, right: 6),
          decoration: on ? box.copyWith(border: Border.all(color: AppColors.primary.withValues(alpha: 0.6))) : box,
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Flexible(
              child: Text(label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800, color: AppColors.primary)),
            ),
            const SizedBox(width: 4),
            const Icon(Icons.keyboard_arrow_down_rounded, color: AppColors.primary),
          ]),
        ),
      ),
    );
  }

  /// The areas of a territory: the server's list when it sends one, else the areas of the outlets loaded for it.
  List<String> _areasOf(Map<String, dynamic>? territory) {
    if (territory == null) return const [];
    final names = <String>{};
    final sent = territory['areas'];
    if (sent is List) {
      for (final a in sent) {
        final n = a is Map ? asText(a['name']) : asText(a);
        if (n != null) names.add(n);
      }
    }
    if (names.isEmpty) {
      for (final c in _clients) {
        final t = c['territory'];
        if (t is Map && t['id'] != territory['id']) continue;
        final area = outletArea(c);
        if (area != null) names.add(area);
      }
    }
    return names.toList()..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
  }

  /// The master id of an area the server sent for this territory (null for one worked out from the outlets).
  int? _areaIdOf(Map<String, dynamic>? territory, String? name) {
    final sent = territory?['areas'];
    if (name == null || sent is! List) return null;
    for (final a in sent) {
      if (a is Map && asText(a['name']) == name) return (a['id'] as num?)?.toInt();
    }
    return null;
  }

  /// The loaded list narrowed to the chosen area, in case the server does not filter by area yet.
  List<Map<String, dynamic>> get _shownClients {
    var list = _area == null ? _clients : _clients.where((c) => outletArea(c) == _area).toList();
    if (widget.excludeLeads) {
      list = list.where((c) {
        final cat = '${c['category_type'] ?? ''}'.toLowerCase();
        final isLead = c['is_lead'] == true || cat == 'lead' || c['status'] == 'new_lead';
        return !isLead;
      }).toList();
    }
    if (widget.onboardedOnly) {
      list = list.where((c) {
        final cat = '${c['category_type'] ?? ''}'.toLowerCase();
        final isLead = c['is_lead'] == true || cat == 'lead' || c['status'] == 'new_lead';
        if (isLead) return false;
        if (c['onboard_pending'] == true) return false;
        final isDist = c['is_distributor'] == true || cat == 'distributor';
        final isOnboarded = c['onboarded'] == true || c['status'] == 'onboarded';
        return isOnboarded || isDist;
      }).toList();
    }
    if (widget.allowedCategoryIds != null && widget.allowedCategoryIds!.isNotEmpty) {
      final allowed = widget.allowedCategoryIds!.toSet();
      list = list.where((c) {
        final cid = (c['category'] as Map?)?['id'];
        return cid != null && allowed.contains(cid);
      }).toList();
    }
    return list;
  }

  static const _kindLabels = {
    'all': 'All',
    'outlet': 'Outlets',
    'distributor': 'Distributors',
    'lead': 'Leads',
    'never': 'Never Visited',
  };

  Map<String, String> get _activeKindLabels => _isOutletOnly
      ? const {
          'all': 'All Outlets',
          'never': 'Never Visited',
        }
      : (widget.excludeLeads ? {for (final e in _kindLabels.entries) if (e.key != 'lead') e.key: e.value} : _kindLabels);

  /// Which choice of [_activeKindLabels] is on now.
  String get _kindNow {
    if (_neverVisited) return 'never';
    if (_isOutletOnly) return 'all';
    final labels = _activeKindLabels;
    return labels.containsKey(_kind) ? _kind : 'all';
  }

  Future<void> _loadFilterLists() async {
    try {
      final data = await Services.api.get('/api/v1/clients/filters') as Map<String, dynamic>;
      if (mounted) {
        setState(() {
          _rawTerritories = ((data['territories'] as List?) ?? []).cast<Map<String, dynamic>>();
          _rawBeats = ((data['beats'] as List?) ?? []).cast<Map<String, dynamic>>();
        });
      }
    } catch (_) {
      // Older server: the extra filters simply do not appear.
    }
  }

  /// Narrow the list to a territory, an area and one or more beats, and group it.
  Future<void> _openFilterSheet() async {
    if (_territories.isEmpty && _beats.isEmpty) await _loadFilterLists();
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      clipBehavior: Clip.antiAlias,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(28))),
      builder: (sheet) => StatefulBuilder(
        builder: (context, setSheet) {
          final beats = _beats.where((b) => _territoryId == null || b['territory_id'] == _territoryId).toList()
            ..sort((a, b) => '${a['name']}'.toLowerCase().compareTo('${b['name']}'.toLowerCase()));
          final areas = _areasOf(_territory);

          Widget heading(IconData icon, String text) => Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Row(children: [
                  Icon(icon, size: 22, color: AppColors.muted),
                  const SizedBox(width: 12),
                  Text(text, style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 16)),
                ]),
              );

          Widget field({required Widget child, VoidCallback? onTap}) => InkWell(
                borderRadius: BorderRadius.circular(14),
                onTap: onTap,
                child: Container(
                  constraints: const BoxConstraints(minHeight: 54),
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: AppColors.border),
                  ),
                  child: child,
                ),
              );

          Widget dropdown<T>({
            required T? value,
            required List<DropdownMenuItem<T>> items,
            required String hint,
            required void Function(T?) onChanged,
          }) =>
              field(
                child: DropdownButtonHideUnderline(
                  child: DropdownButton<T>(
                    value: value,
                    isExpanded: true,
                    hint: Text(hint, style: const TextStyle(color: AppColors.muted)),
                    icon: const Icon(Icons.keyboard_arrow_down_rounded, color: AppColors.muted),
                    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: Colors.black87),
                    items: items,
                    onChanged: items.isEmpty ? null : (v) => setSheet(() => onChanged(v)),
                  ),
                ),
              );

          Widget groupOption(String label, String value) {
            final on = _group == value;
            return Expanded(
              child: InkWell(
                borderRadius: BorderRadius.circular(16),
                onTap: () => setSheet(() => _group = value),
                child: Container(
                  height: 52,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: on ? AppColors.primary : Colors.white,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: on ? AppColors.primary : AppColors.border),
                  ),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    if (on) const Padding(padding: EdgeInsets.only(right: 6), child: Icon(Icons.check_rounded, color: Colors.white, size: 20)),
                    Text(label,
                        style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15, color: on ? Colors.white : Colors.black87)),
                  ]),
                ),
              ),
            );
          }

          return SafeArea(
            child: SingleChildScrollView(
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Container(
                  color: AppColors.primary.withValues(alpha: 0.05),
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
                  child: Column(children: [
                    Container(
                      width: 44,
                      height: 4,
                      margin: const EdgeInsets.only(bottom: 14),
                      decoration: BoxDecoration(color: AppColors.muted.withValues(alpha: 0.5), borderRadius: BorderRadius.circular(2)),
                    ),
                    Row(children: [
                      Container(
                        width: 50,
                        height: 50,
                        decoration: BoxDecoration(
                            color: AppColors.primary.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(15)),
                        child: const Icon(Icons.filter_alt_rounded, color: AppColors.primary, size: 26),
                      ),
                      const SizedBox(width: 14),
                      const Expanded(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text('Filter Clients', style: TextStyle(fontWeight: FontWeight.w900, fontSize: 21)),
                          Text('Refine the list with your criteria', style: TextStyle(color: AppColors.muted, fontSize: 14)),
                        ]),
                      ),
                      InkWell(
                        customBorder: const CircleBorder(),
                        onTap: () => Navigator.pop(sheet),
                        child: Container(
                          width: 44,
                          height: 44,
                          decoration: BoxDecoration(
                              shape: BoxShape.circle, color: Colors.white, border: Border.all(color: AppColors.border)),
                          child: const Icon(Icons.close_rounded),
                        ),
                      ),
                    ]),
                  ]),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 18, 16, 8),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    heading(Icons.location_on_outlined, 'Territory'),
                    dropdown<int>(
                      value: _territoryId,
                      hint: 'All territories',
                      items: _territoryItems(),
                      onChanged: (v) {
                        final picked = (v == null || v <= 0) ? null : v;
                        if (picked != _territoryId) {
                          _area = null;
                          _areaId = null;
                          _beatIds.clear();
                        }
                        _territoryId = picked;
                      },
                    ),
                    const SizedBox(height: 22),
                    heading(Icons.map_outlined, 'Area'),
                    dropdown<String>(
                      value: areas.contains(_area) ? _area : null,
                      hint: _territoryId == null
                          ? 'Choose a territory first'
                          : (areas.isEmpty ? 'No areas for this territory yet' : 'All areas'),
                      items: [
                        if (areas.isNotEmpty) const DropdownMenuItem(value: _allAreas, child: Text('All areas')),
                        for (final a in areas) DropdownMenuItem(value: a, child: Text(a, overflow: TextOverflow.ellipsis)),
                      ],
                      onChanged: (v) {
                        final picked = v == _allAreas ? null : v;
                        _area = picked;
                        _areaId = _areaIdOf(_territory, picked);
                      },
                    ),
                    const SizedBox(height: 22),
                    heading(Icons.route_outlined, 'Beat'),
                    field(
                      onTap: beats.isEmpty ? null : () => _pickBeats(beats, setSheet),
                      child: Row(children: [
                        Expanded(
                          child: _beatIds.isEmpty
                              ? Text(beats.isEmpty ? 'No beats' : 'All beats',
                                  style: const TextStyle(color: AppColors.muted, fontSize: 16))
                              : Padding(
                                  padding: const EdgeInsets.symmetric(vertical: 8),
                                  child: Wrap(spacing: 8, runSpacing: 6, children: [
                                    for (final id in _beatIds)
                                      Container(
                                        padding: const EdgeInsets.fromLTRB(14, 6, 8, 6),
                                        decoration: BoxDecoration(
                                            color: AppColors.primary.withValues(alpha: 0.1),
                                            borderRadius: BorderRadius.circular(10)),
                                        child: Row(mainAxisSize: MainAxisSize.min, children: [
                                          Text(
                                              '${_beats.firstWhere((b) => b['id'] == id, orElse: () => {'name': '#$id'})['name']}',
                                              style: const TextStyle(
                                                  color: AppColors.primary, fontWeight: FontWeight.w700, fontSize: 15)),
                                          const SizedBox(width: 6),
                                          InkWell(
                                            onTap: () => setSheet(() => _beatIds.remove(id)),
                                            child: const Icon(Icons.close_rounded, size: 20, color: AppColors.primary),
                                          ),
                                        ]),
                                      ),
                                  ]),
                                ),
                        ),
                        const Icon(Icons.keyboard_arrow_down_rounded, color: AppColors.muted),
                      ]),
                    ),
                    const SizedBox(height: 22),
                    heading(Icons.grid_view_rounded, 'Group by'),
                    Row(children: [
                      groupOption('None', 'none'),
                      const SizedBox(width: 10),
                      groupOption('Territory', 'territory'),
                    ]),
                    const SizedBox(height: 10),
                    Row(children: [
                      groupOption('Area', 'area'),
                      const SizedBox(width: 10),
                      groupOption('Beat', 'beat'),
                    ]),
                  ]),
                ),
                const Divider(height: 28),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                  child: Row(children: [
                    Expanded(
                      flex: 4,
                      child: OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size.fromHeight(56),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                        ),
                        onPressed: () => setSheet(() {
                          _territoryId = null;
                          _area = null;
                          _areaId = null;
                          _beatIds.clear();
                          _group = 'none';
                        }),
                        icon: const Icon(Icons.refresh_rounded),
                        label: const Text('Clear All', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      flex: 5,
                      child: GradientButton(label: 'Apply Filter', icon: Icons.check_rounded, onPressed: () => Navigator.pop(sheet)),
                    ),
                  ]),
                ),
              ]),
            ),
          );
        },
      ),
    );
    if (mounted) {
      setState(_openGroups.clear);
      _load();
    }
  }

  static const _allAreas = '__all_areas__';

  /// The territory dropdown: "All", then Primary, Secondary and Other under their own labels,
  /// each in alphabetical order. A label is a disabled row (its value is negative, so no territory clashes with it).
  List<DropdownMenuItem<int>> _territoryItems() {
    int byName(Map<String, dynamic> a, Map<String, dynamic> b) =>
        territoryLabel(a).toLowerCase().compareTo(territoryLabel(b).toLowerCase());
    Widget label(String text) => Text(text.toUpperCase(),
        style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w900, letterSpacing: 0.6, color: AppColors.muted));
    final items = <DropdownMenuItem<int>>[
      const DropdownMenuItem(value: 0, child: Text('All territories')),
    ];
    var header = -1;
    for (final (kind, title) in const [
      ('primary', 'Primary Territory'),
      ('secondary', 'Secondary Territory'),
      ('other', 'Other (team / beat)'),
    ]) {
      final rows = _territories.where((t) => (t['kind'] ?? 'primary') == kind).toList()..sort(byName);
      if (rows.isEmpty) continue;
      items.add(DropdownMenuItem(value: header--, enabled: false, child: label(title)));
      for (final t in rows) {
        items.add(DropdownMenuItem(
          value: t['id'] as int,
          child: Padding(
            padding: const EdgeInsets.only(left: 8),
            child: Text(territoryLabel(t), overflow: TextOverflow.ellipsis),
          ),
        ));
      }
    }
    return items;
  }

  /// Tick one or more beats.
  Future<void> _pickBeats(List<Map<String, dynamic>> beats, StateSetter setSheet) async {
    await showDialog<void>(
      context: context,
      builder: (dialog) => StatefulBuilder(
        builder: (context, setDialog) => AlertDialog(
          title: const Text('Select beats'),
          contentPadding: const EdgeInsets.only(top: 8),
          content: SizedBox(
            width: double.maxFinite,
            child: ListView(shrinkWrap: true, children: [
              for (final b in beats)
                CheckboxListTile(
                  value: _beatIds.contains(b['id']),
                  title: Text('${b['name']}'),
                  onChanged: (on) => setDialog(() => on == true ? _beatIds.add(b['id'] as int) : _beatIds.remove(b['id'])),
                ),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => setDialog(_beatIds.clear), child: const Text('Clear')),
            FilledButton(onPressed: () => Navigator.pop(dialog), child: const Text('Done')),
          ],
        ),
      ),
    );
    setSheet(() {});
  }

  /// One of the filter choices: a kind of contact, everybody, or those never visited.
  void _applyKind(String kind) {
    setState(() {
      _kind = kind;
      _neverVisited = kind == 'never';
      _categoryId = null;
    });
    _load();
  }

  Widget _categoryChips() {
    final chips = [<String, dynamic>{'id': null, 'name': 'All', 'type': null}, ..._categories];
    return SizedBox(
      height: 46,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        children: [
          for (final category in chips)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: _chip(
                icon: _categoryIcon(category['type'] as String?),
                label: '${category['name']}',
                count: _countFor(category['id'] as int?),
                selected: _categoryId == category['id'],
                onTap: () {
                  setState(() => _categoryId = category['id'] as int?);
                  _load();
                },
              ),
            ),
        ],
      ),
    );
  }

  Widget _chip({
    required IconData icon,
    required String label,
    required int count,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return InkWell(
      borderRadius: BorderRadius.circular(22),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
        decoration: BoxDecoration(
          color: selected ? AppColors.primary : Colors.white,
          borderRadius: BorderRadius.circular(22),
          border: Border.all(color: selected ? AppColors.primary : AppColors.border),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 16, color: selected ? Colors.white : AppColors.muted),
            const SizedBox(width: 6),
            Text(label,
                style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: selected ? Colors.white : AppColors.text)),
            if (count > 0) ...[
              const SizedBox(width: 6),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                decoration: BoxDecoration(
                  color: selected ? Colors.white : AppColors.background,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text('$count',
                    style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w800,
                        color: selected ? AppColors.primary : AppColors.muted)),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _filterRow() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
      child: Row(
        children: [
          _chip(
            icon: Icons.near_me_rounded,
            label: 'Nearby',
            count: 0,
            selected: _nearby,
            onTap: () {
              if (_nearby) return;
              setState(() => _nearby = true);
              _load();
            },
          ),
          const SizedBox(width: 8),
          _chip(
            icon: Icons.format_list_bulleted_rounded,
            label: _isOutletOnly ? 'All Outlets' : 'All ${_clientLabel}s',
            count: 0,
            selected: !_nearby,
            onTap: () {
              if (!_nearby) return;
              setState(() => _nearby = false);
              _load();
            },
          ),
          const Spacer(),
          Container(
            padding: const EdgeInsets.only(left: 10, right: 2),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: AppColors.border),
            ),
            child: DropdownButtonHideUnderline(
              child: DropdownButton<String>(
                value: _sort,
                isDense: true,
                borderRadius: BorderRadius.circular(14),
                icon: const Icon(Icons.keyboard_arrow_down_rounded, size: 18, color: AppColors.muted),
                style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: AppColors.text),
                items: const [
                  DropdownMenuItem(value: 'latest', child: Text('Latest')),
                  DropdownMenuItem(value: 'name', child: Text('Name')),
                  DropdownMenuItem(value: 'nearest', child: Text('Nearest')),
                  DropdownMenuItem(value: 'visited', child: Text('Visited')),
                ],
                onChanged: (value) {
                  if (value == null) return;
                  setState(() {
                    _sort = value;
                    _sortClients();
                  });
                },
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// How many of each kind this person is looking after.
  Widget _countsCard() {
    final rows = ((_counts['categories'] as List?) ?? []).cast<Map<String, dynamic>>();
    int ofType(String type) =>
        rows.where((r) => r['type'] == type).fold<int>(0, (sum, r) => sum + ((r['count'] as num?) ?? 0).toInt());
    final never = ((_counts['never_visited'] as num?) ?? 0).toInt();
    final grandTotal = ((_counts['grand_total'] ?? _counts['total']) as num? ?? _total).toInt();

    if (_isOutletOnly) {
      final outletTotal = ((_counts['total'] as num?) ?? _total).toInt();
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
        child: Card(
          margin: EdgeInsets.zero,
          child: Padding(
            padding: const EdgeInsets.all(8),
            child: Row(
              children: [
                _countBox(Icons.storefront_rounded, '$outletTotal', 'Total Outlets', AppColors.primary,
                    () => _applyKind('all'), selected: _kindNow == 'all'),
                _countBox(Icons.visibility_off_rounded, '$never', 'Never Visited', AppColors.danger,
                    () => _applyKind('never'), selected: _kindNow == 'never'),
              ],
            ),
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
      child: Card(
        margin: EdgeInsets.zero,
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: Row(
            children: [
              _countBox(Icons.groups_2_rounded, '$grandTotal', 'Total', AppColors.primary,
                  () => _applyKind('all'), selected: _kindNow == 'all'),
              _countBox(Icons.storefront_rounded, '${ofType('outlet')}', 'Outlet', AppColors.success,
                  () => _applyKind('outlet'), selected: _kindNow == 'outlet'),
              _countBox(Icons.local_shipping_rounded, '${ofType('distributor')}', 'Distributor', AppColors.purple,
                  () => _applyKind('distributor'), selected: _kindNow == 'distributor'),
              // No Lead box when picking for a PO or a payment: a lead is never offered there.
              if (!widget.excludeLeads)
                _countBox(Icons.person_add_alt_1_rounded, '${ofType('lead')}', 'Lead', AppColors.warning,
                    () => _applyKind('lead'), selected: _kindNow == 'lead'),
              _countBox(Icons.visibility_off_rounded, '$never', 'Never Visited', AppColors.danger,
                  () => _applyKind('never'), selected: _kindNow == 'never'),
            ],
          ),
        ),
      ),
    );
  }

  Widget _countBox(IconData icon, String value, String label, Color tint, VoidCallback onTap, {bool selected = false}) => Expanded(
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: onTap,
          child: Container(
          margin: const EdgeInsets.symmetric(horizontal: 2),
          padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 6),
          decoration: BoxDecoration(
            color: selected ? tint.withValues(alpha: 0.16) : tint.withValues(alpha: 0.07),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: selected ? tint : Colors.transparent,
              width: selected ? 1.5 : 1,
            ),
          ),
          child: Column(
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(11)),
                child: Icon(icon, size: 17, color: tint),
              ),
              const SizedBox(height: 6),
              Text(value, style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 16)),
              Text(label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 11, color: AppColors.muted)),
            ],
          ),
        ),
        ),
      );

  Widget _resultRow() {
    final label = _isOutletOnly ? 'outlet' : _clientLabel.toLowerCase();
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 2, 16, 6),
      child: Row(
        children: [
          Text('$_total $label${_total == 1 ? '' : 's'} found',
              style: const TextStyle(fontSize: 12.5, color: AppColors.muted, fontWeight: FontWeight.w600)),
          const Spacer(),
          Container(
            padding: const EdgeInsets.all(3),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(22),
              border: Border.all(color: AppColors.border),
            ),
            child: Row(
              children: [
                _viewButton(Icons.format_list_bulleted_rounded, 'List', !_showMap,
                    () => setState(() => _showMap = false)),
                _viewButton(Icons.map_rounded, 'Map', _showMap, () { setState(() => _showMap = true); if (_points.isEmpty) _loadPoints(); }),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _viewButton(IconData icon, String label, bool selected, VoidCallback onTap) => InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
          decoration: BoxDecoration(
            color: selected ? AppColors.primary : Colors.transparent,
            borderRadius: BorderRadius.circular(20),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 16, color: selected ? Colors.white : AppColors.muted),
              const SizedBox(width: 5),
              Text(label,
                  style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w800,
                      color: selected ? Colors.white : AppColors.muted)),
            ],
          ),
        ),
      );

  Widget _list() {
    return RefreshIndicator(
      onRefresh: _load,
      child: _shownClients.isEmpty && !_loading
          ? ListView(children: [
              EmptyView(
                icon: Icons.storefront_rounded,
                text: _nearby ? 'No ${_clientLabel.toLowerCase()}s within 25 km' : 'No ${_clientLabel.toLowerCase()}s found',
              ),
            ])
          : Builder(builder: (context) {
              final rows = _groupedRows();
              if (_group != 'none' && !_listsAsked && _territories.isEmpty && _beats.isEmpty) {
                _listsAsked = true;
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (mounted) _loadFilterLists();
                });
              }
              if (_group != 'none' && _clients.length < _total) {
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (mounted) _loadMore();
                });
              }
              return ListView.builder(
              controller: _scroll,
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 96),
              itemCount: rows.length + (_clients.length < _total ? 1 : 0),
              itemBuilder: (_, i) {
                if (i >= rows.length) {
                  return const Padding(
                    padding: EdgeInsets.all(16),
                    child: Center(child: SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2))),
                  );
                }
                final row = rows[i];
                if (row is String) {
                  return Padding(
                    padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
                    child: Text(row, style: const TextStyle(color: AppColors.muted, fontSize: 12.5)),
                  );
                }
                if (row is _GroupHeader) {
                  final open = _openGroups.contains(row.key);
                  return Padding(
                    padding: const EdgeInsets.only(top: 8, bottom: 2),
                    child: Material(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(14),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(14),
                        onTap: () => setState(() => open ? _openGroups.remove(row.key) : _openGroups.add(row.key)),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                          child: Row(children: [
                            Expanded(
                              child: Text(row.label,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 14.5, color: AppColors.primary)),
                            ),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
                              decoration: BoxDecoration(
                                  color: AppColors.primary.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(12)),
                              child: Text('${row.count}',
                                  style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 12.5, color: AppColors.primary)),
                            ),
                            Icon(open ? Icons.keyboard_arrow_up_rounded : Icons.keyboard_arrow_down_rounded,
                                color: AppColors.muted),
                          ]),
                        ),
                      ),
                    ),
                  );
                }
                final c = row as Map<String, dynamic>;
                return ClientTile(client: c, onTap: () => _open(c));
              },
              );
            }),
    );
  }

  /// The list as rows when grouping is on: every territory, area or beat of the masters gets a header with its
  /// count (an empty one is left out), a contact appears under each beat or territory it belongs to, and contacts
  /// Long-press the title: which rule built this list on the server, and the settings behind it.
  Future<void> _showRuleDebug() async {
    String text;
    try {
      final data = await Services.api.get('/api/v1/clients/rule-debug', query: {'member': _effectiveMember}) as Map<String, dynamic>;
      text = data.entries.map((e) => '${e.key}: ${e.value}').join('\n');
    } catch (e) {
      text = 'No answer from the server ($e).\nIt is not running the latest ff_mobile_api: upgrade it.';
    }
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('Client list rule'),
        content: SingleChildScrollView(child: SelectableText(text, style: const TextStyle(fontSize: 12))),
        actions: [TextButton(onPressed: () => Navigator.pop(d), child: const Text('OK'))],
      ),
    );
  }

  /// with none are gathered under "No ...". Every group starts closed.
  List<Object> _groupedRows() {
    if (_group == 'none') return List<Object>.from(_shownClients);
    final groups = <String, _Group>{};
    final none = _Group('none', const {'territory': 'No territory', 'area': 'No area', 'beat': 'No beat'}[_group] ?? 'None');

    // The masters in scope, so a group with nobody in it is still listed.
    // In employee mode (a manager too) the territory groups are the person's own, however many secondary
    // territories a contact carries.
    final own = !_teamView;
    final inScope = _territories.where((t) =>
        (_territoryId == null || t['id'] == _territoryId) && !(own && _group == 'territory' && t['kind'] == 'other'));
    if (_group == 'territory') {
      for (final t in inScope) {
        groups['t${t['id']}'] = _Group('t${t['id']}', territoryLabel(t));
      }
    } else if (_group == 'area') {
      for (final t in inScope) {
        for (final a in ((t['areas'] as List?) ?? const [])) {
          if (a is Map && (_areaId == null || a['id'] == _areaId)) groups['a${a['id']}'] = _Group('a${a['id']}', '${a['name']}');
        }
      }
    } else {
      for (final b in _beats) {
        if (_territoryId != null && b['territory_id'] != _territoryId) continue;
        if (_beatIds.isNotEmpty && !_beatIds.contains(b['id'])) continue;
        groups['b${b['id']}'] = _Group('b${b['id']}', '${b['name']}');
      }
    }
    // With that filter on, only its own groups; otherwise a group the lists did not know of is added as it turns up.
    final restricted = switch (_group) {
      'territory' => _territoryId != null || own,
      'area' => _areaId != null || _territoryId != null,
      _ => _beatIds.isNotEmpty || _territoryId != null,
    };

    List<(String, String)> refsOf(Map<String, dynamic> c) {
      (String, String)? ref(Object? r, String prefix) =>
          r is Map && r['id'] != null ? ('$prefix${r['id']}', '${r['name']}') : null;
      switch (_group) {
        case 'territory':
          final many = (c['territories'] as List?) ?? const [];
          return [
            for (final r in many.isNotEmpty ? many : [c['territory']])
              if (ref(r, 't') != null) ref(r, 't')!,
          ];
        case 'area':
          if (c.containsKey('area_master')) {
            final r = ref(c['area_master'], 'a');
            return r == null ? const [] : [r];
          }
          // An older server: the area worked out from the outlet, matched to the master by name.
          final name = outletArea(c);
          if (name == null) return const [];
          for (final g in groups.values) {
            if (g.label.toLowerCase() == name.toLowerCase()) return [(g.key, g.label)];
          }
          return [('n$name', name)];
        default:
          return [
            for (final r in ((c['routes'] as List?) ?? const []))
              if (ref(r, 'b') != null) ref(r, 'b')!,
          ];
      }
    }

    for (final c in _shownClients) {
      var placed = false;
      for (final (key, label) in refsOf(c)) {
        final g = groups[key] ?? (restricted ? null : (groups[key] = _Group(key, label)));
        if (g == null) continue;
        g.clients.add(c);
        placed = true;
      }
      if (!placed) none.clients.add(c);
    }

    int byName(Map<String, dynamic> a, Map<String, dynamic> b) =>
        '${a['name']}'.toLowerCase().compareTo('${b['name']}'.toLowerCase());
    final ordered = groups.values.toList()..sort((a, b) => a.label.toLowerCase().compareTo(b.label.toLowerCase()));
    if (none.clients.isNotEmpty) ordered.add(none);
    final rows = <Object>[];
    for (final g in ordered) {
      // A group nobody is in is not listed: a 0 row only gets in the way.
      if (g.clients.isEmpty) continue;
      rows.add(_GroupHeader(g.key, g.label, g.clients.length));
      if (!_openGroups.contains(g.key)) continue;
      if (g.clients.isEmpty) {
        rows.add('No contacts in this group yet.');
      } else {
        rows.addAll(g.clients..sort(byName));
      }
    }
    return rows;
  }

  /// What to draw right now: the points on screen, grouped for this zoom.
  ///
  /// Worked out once per view rather than per frame. Grouping is cheap, but
  /// nine thousand points times sixty frames a second is not, and the bubbles
  /// only ever change when the zoom step or the view does.
  List<MapCluster> _visibleClusters() {
    final view = _view;
    final step = _zoom.round();
    final key = view == null
        ? 'all:$step:${_points.length}'
        : '$step:${view.south.toStringAsFixed(2)}:${view.west.toStringAsFixed(2)}:'
            '${view.north.toStringAsFixed(2)}:${view.east.toStringAsFixed(2)}:${_points.length}';
    if (key == _clusterKey) return _clusters;
    final inView = view == null
        ? _points
        : _points
            .where((p) => view.holds((p['lat'] as num).toDouble(), (p['lng'] as num).toDouble()))
            .toList();
    _clusters = clusterPoints(inView, step.toDouble());
    _clusterKey = key;
    return _clusters;
  }

  Widget _map() {
    final located = _points.isNotEmpty
        ? _points
        : _clients.where((c) => c['lat'] != null).toList();
    if (located.isEmpty && _me == null) {
      return _pointsLoading
          ? const LoadingView()
          : const EmptyView(icon: Icons.location_off_rounded, text: 'No contacts with a GPS location');
    }
    final centre = _centre ??
        _me ??
        LatLng((located.first['lat'] as num).toDouble(), (located.first['lng'] as num).toDouble());
    final clusters = _visibleClusters();
    if (SdkMap.available) {
      // Google's own map, drawn by the phone: no charge, and the roads people know.
      return Stack(
        children: [
          SdkMap(
            centre: centre,
            zoom: _zoom,
            myLocation: _me,
            onCameraIdle: (view) {
              if (!mounted) return;
              // Redraw only when the bubbles could actually differ.
              final moved = _view == null ||
                  (view.zoom.round() != _zoom.round()) ||
                  ((view.centre.latitude - _view!.centre.latitude).abs() >
                      (view.north - view.south).abs() * 0.25) ||
                  ((view.centre.longitude - _view!.centre.longitude).abs() >
                      (view.east - view.west).abs() * 0.25);
              if (!moved) return;
              setState(() {
                _view = view;
                _zoom = view.zoom;
              });
            },
            pins: [
              for (final cluster in clusters)
                SdkPin(
                  // Steady ids: a bubble that has not changed is not redrawn.
                  id: '${cluster.centre.latitude.toStringAsFixed(4)},'
                      '${cluster.centre.longitude.toStringAsFixed(4)}x${cluster.items.length}',
                  point: cluster.centre,
                  count: cluster.items.length,
                  label: cluster.isSingle ? '${cluster.items.first['name']}' : null,
                  colour: cluster.isSingle && cluster.items.first['approval_state'] != 'approved'
                      ? AppColors.warning
                      : AppColors.primary,
                  onTap: () => cluster.isSingle ? _openPoint(cluster.items.first) : _openCluster(cluster),
                ),
            ],
          ),
          _mapCount(located.length, google: true),
          if (_pointsLoading)
            const Positioned(
              top: 10,
              left: 0,
              right: 0,
              child: Center(
                child: SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.5)),
              ),
            ),
        ],
      );
    }
    return Stack(
      children: [
        AppMap(
          controller: _mapController,
          center: centre,
          zoom: 12,
          myLocation: _me,
          onCamera: (camera) {
            if ((camera.zoom - _zoom).abs() > 0.15 && mounted) {
              setState(() => _zoom = camera.zoom);
            }
          },
          fitPoints: [
            if (_me != null) _me!,
            for (final c in located) LatLng((c['lat'] as num).toDouble(), (c['lng'] as num).toDouble()),
          ],
          children: [
            MarkerLayer(
              markers: [
                if (_me != null)
                  Marker(
                      point: _me!,
                      width: MyLocationDot.size,
                      height: MyLocationDot.size,
                      child: const MyLocationDot()),
              ],
            ),
            MarkerLayer(
              alignment: Alignment.topCenter,
              markers: [
                for (final cluster in clusters)
                  if (cluster.isSingle)
                    Marker(
                      point: cluster.centre,
                      width: MapPinWithLabel.size.width,
                      height: MapPinWithLabel.size.height,
                      alignment: Alignment.topCenter,
                      child: MapPinWithLabel(
                        label: '${cluster.items.first['name']}',
                        color: cluster.items.first['approval_state'] == 'approved'
                            ? AppColors.primary
                            : AppColors.warning,
                        icon: Icons.storefront_rounded,
                        onTap: () => _open(cluster.items.first),
                      ),
                    )
                  else
                    Marker(
                      point: cluster.centre,
                      width: ClusterBubble.sizeFor(cluster.items.length),
                      height: ClusterBubble.sizeFor(cluster.items.length),
                      alignment: Alignment.center,
                      child: ClusterBubble(
                        count: cluster.items.length,
                        onTap: () => _openCluster(cluster),
                      ),
                    ),
              ],
            ),
          ],
        ),
        _mapCount(located.length),
      ],
    );
  }

  /// How many customers the map is showing, and which map is drawing them.
  Widget _mapCount(int count, {bool google = false}) => Positioned(
          left: 12,
          bottom: 12,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(20),
              boxShadow: const [BoxShadow(color: Color(0x1A0F1B3D), blurRadius: 10, offset: Offset(0, 3))],
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(google ? Icons.verified_rounded : Icons.public_rounded,
                    size: 13, color: google ? AppColors.success : AppColors.muted),
                const SizedBox(width: 5),
                Text('$count on the map · ${google ? 'Google map (free)' : 'Free map'}',
                    style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
              ],
            ),
          ),
      );

  /// Zoom into a bubble; when it holds customers at one spot, list them instead.
  void _openCluster(MapCluster cluster) {
    // Far out, a bubble means "look closer here" rather than "list these".
    if (_zoom < 15.5) {
      final closer = math.min(_zoom + 2.5, 17.0);
      if (!SdkMap.available) _mapController.move(cluster.centre, closer);
      setState(() {
        _zoom = closer;
        _centre = cluster.centre;
        _clusterKey = '';
      });
      return;
    }
    showModalBottomSheet<void>(
      context: context,
      builder: (_) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.symmetric(vertical: 8),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
              child: Text('${cluster.items.length} ${_clientLabel.toLowerCase()}s here',
                  style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
            ),
            for (final client in cluster.items)
              if (client.containsKey('category'))
                ClientTile(
                    client: client,
                    onTap: () {
                      Navigator.of(context).pop();
                      _open(client);
                    })
              else
                ListTile(
                  leading: const CircleAvatar(
                    backgroundColor: Color(0xFFE8EFFF),
                    child: Icon(Icons.storefront_rounded, color: AppColors.primary),
                  ),
                  title: Text('${client['name']}', style: const TextStyle(fontWeight: FontWeight.w600)),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () {
                    Navigator.of(context).pop();
                    _openPoint(client);
                  },
                ),
          ],
        ),
      ),
    );
  }
}

class ClientTile extends StatelessWidget {
  const ClientTile({super.key, required this.client, this.onTap});

  final Map<String, dynamic> client;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final category = asText((client['category'] as Map?)?['name']);
    final pending = client['approval_state'] == 'pending';
    final name = '${client['name']}';
    final address = asText(client['address']) ?? asText((client['district'] as Map?)?['name']) ?? '';
    final owners = ((client['assigned_to'] as List?) ?? []).cast<Map<String, dynamic>>();
    final phone = asText(client['phone']);
    final located = client['lat'] != null;
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 8, 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Stack(
                    children: [
                      CircleAvatar(
                        radius: 24,
                        backgroundColor: AppColors.primary.withValues(alpha: 0.1),
                        child: Text(name.isNotEmpty ? name[0].toUpperCase() : '?',
                            style: const TextStyle(
                                color: AppColors.primary, fontWeight: FontWeight.w900, fontSize: 18)),
                      ),
                      Positioned(
                        right: 0,
                        bottom: 0,
                        child: Container(
                          padding: const EdgeInsets.all(3),
                          decoration: BoxDecoration(
                            color: AppColors.primary,
                            shape: BoxShape.circle,
                            border: Border.all(color: Colors.white, width: 2),
                          ),
                          child: const Icon(Icons.storefront_rounded, size: 9, color: Colors.white),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(width: 11),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 16)),
                        const SizedBox(height: 4),
                        Wrap(
                          spacing: 6,
                          runSpacing: 4,
                          children: [
                            if (category != null) _tag(category, AppColors.muted, AppColors.background),
                            _dotTag(pending ? 'Pending' : 'Active',
                                pending ? AppColors.warning : AppColors.success),
                            if (client['risk_level'] != null) ...[
                              () {
                                final risk = '${client['risk_level']}'.toLowerCase();
                                final color = switch (risk) {
                                  'high' => AppColors.danger,
                                  'medium' => AppColors.warning,
                                  _ => AppColors.success,
                                };
                                return _tag('Risk: ${risk[0].toUpperCase()}${risk.substring(1)}', color, color.withValues(alpha: 0.12));
                              }(),
                            ],
                          ],
                        ),
                        if (address.isNotEmpty) ...[
                          const SizedBox(height: 5),
                          Row(
                            children: [
                              const Icon(Icons.location_on_outlined, size: 13, color: AppColors.muted),
                              const SizedBox(width: 3),
                              Expanded(
                                child: Text(address,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(fontSize: 12, color: AppColors.muted)),
                              ),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                  Column(
                    children: [
                      Row(
                        children: [
                          if (phone != null) _round(Icons.call_rounded, () => callNumber(phone)),
                          if (located)
                            _round(Icons.near_me_rounded,
                                () => openDirections(client['lat'] as num, client['lng'] as num)),
                        ],
                      ),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Container(height: 1, color: AppColors.border),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: _foot(Icons.calendar_today_rounded, 'Last visited', lastVisitLabel(client),
                        AppColors.primary),
                  ),
                  Container(width: 1, height: 26, color: AppColors.border),
                  Expanded(
                    child: _foot(
                        Icons.person_rounded,
                        owners.length > 1 ? 'Assigned to' : 'Assigned to',
                        owners.isEmpty
                            ? 'Nobody'
                            : (owners.length == 1
                                ? '${owners.first['name']}'
                                : '${owners.first['name']} +${owners.length - 1}'),
                        AppColors.purple),
                  ),
                  if (client['distance_m'] != null)
                    Padding(
                      padding: const EdgeInsets.only(left: 4, right: 4),
                      child: Text(fmtDistance(client['distance_m'] as num?),
                          style: const TextStyle(
                              fontSize: 12, fontWeight: FontWeight.w800, color: AppColors.muted)),
                    ),
                  const Icon(Icons.chevron_right_rounded, color: AppColors.muted),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _tag(String text, Color colour, Color background) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(color: background, borderRadius: BorderRadius.circular(9)),
        child: Text(text, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: colour)),
      );

  Widget _dotTag(String text, Color colour) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: colour.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(9),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(width: 6, height: 6, decoration: BoxDecoration(color: colour, shape: BoxShape.circle)),
            const SizedBox(width: 4),
            Text(text, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: colour)),
          ],
        ),
      );

  Widget _round(IconData icon, VoidCallback onTap) => Padding(
        padding: const EdgeInsets.only(left: 6),
        child: Material(
          color: AppColors.background,
          shape: const CircleBorder(),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: onTap,
            child: Padding(padding: const EdgeInsets.all(8), child: Icon(icon, size: 17, color: AppColors.primary)),
          ),
        ),
      );

  Widget _foot(IconData icon, String label, String value, Color tint) => Row(
        children: [
          Icon(icon, size: 15, color: tint),
          const SizedBox(width: 6),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(label, style: const TextStyle(fontSize: 10.5, color: AppColors.muted)),
                Text(value,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800)),
              ],
            ),
          ),
        ],
      );
}


/// One group of the grouped client list while it is being built.
class _Group {
  _Group(this.key, this.label);

  final String key;
  final String label;
  final List<Map<String, dynamic>> clients = [];
}

/// The header row of a group: its name and how many contacts it holds.
class _GroupHeader {
  const _GroupHeader(this.key, this.label, this.count);

  final String key;
  final String label;
  final int count;
}
