import 'package:flutter/material.dart';

import '../app_session.dart';
import '../ravelry/models.dart';
import '../theme.dart';

/// The project page's needles and yarn, each with a way to change them.
class ProjectGear extends StatelessWidget {
  const ProjectGear({super.key, required this.session, required this.project});

  final AppSession session;
  final Project project;

  @override
  Widget build(BuildContext context) {
    final needles = project.needleSizes;
    final yarns = project.yarns;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _Heading(
          title: 'Needles',
          action: needles.isEmpty ? 'Add needles' : 'Edit',
          icon: needles.isEmpty ? Icons.add : Icons.edit_outlined,
          onPressed: () => _editNeedles(context),
        ),
        if (needles.isEmpty)
          const _None()
        else
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [for (final size in needles) Chip(label: Text(size.name), visualDensity: VisualDensity.compact)],
          ),
        const SizedBox(height: 8),
        _Heading(
          title: yarns.length > 1 ? 'Yarns' : 'Yarn',
          action: 'Add yarn',
          icon: Icons.add,
          onPressed: () => _addYarn(context),
        ),
        if (yarns.isEmpty) const _None(),
        for (final yarn in yarns) _YarnRow(yarn: yarn, onTap: () => _editYarn(context, yarn)),
      ],
    );
  }

  Future<void> _editNeedles(BuildContext context) async {
    final chosen = await showModalBottomSheet<List<NeedleSize>>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => NeedlePickerSheet(
        session: session,
        initial: project.needleSizes,
        craft: project.craftName?.toLowerCase() == 'crochet' ? 'crochet' : 'knitting',
      ),
    );
    if (chosen == null) return;
    final problem = await session.saveNeedles(project, chosen);
    if (problem != null && context.mounted) _say(context, problem);
  }

  Future<void> _addYarn(BuildContext context) async {
    final pick = await showModalBottomSheet<YarnPick>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => YarnPickerSheet(session: session, project: project),
    );
    if (pick == null || !context.mounted) return;
    final amount = await showModalBottomSheet<YarnAmount>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => YarnAmountSheet(
        title: pick.title,
        subtitle: pick.subtitle,
        colorway: pick.stash?.colorway,
        colorwayLocked: pick.stash != null,
        offerStash: pick.yarn != null && session.connected && !project.isOnPhoneOnly,
        saveLabel: 'Add to ${project.name}',
      ),
    );
    if (amount == null || amount.remove || !context.mounted) return;
    _say(context, 'Adding ${pick.title}…');
    final problem = await session.addYarn(
      project,
      stash: pick.stash,
      yarn: pick.yarn,
      name: pick.name,
      colorway: amount.colorway,
      skeins: amount.skeins,
      grams: amount.grams,
      addToStash: amount.addToStash,
    );
    if (context.mounted) _say(context, problem ?? 'Added ${pick.title}.');
  }

  Future<void> _editYarn(BuildContext context, ProjectYarn yarn) async {
    final amount = await showModalBottomSheet<YarnAmount>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => YarnAmountSheet(
        title: yarn.fullName,
        subtitle: yarn.stashId != null ? 'From your stash' : null,
        colorway: yarn.colorway,
        colorwayLocked: yarn.stashId != null,
        skeins: yarn.skeins,
        grams: yarn.grams,
        saveLabel: 'Save',
        canRemove: true,
      ),
    );
    if (amount == null || !context.mounted) return;
    final problem = amount.remove
        ? await session.removeYarn(project, yarn)
        : await session.updateYarn(
            project,
            yarn,
            colorway: amount.colorway,
            skeins: amount.skeins,
            grams: amount.grams,
          );
    if (problem != null && context.mounted) _say(context, problem);
  }

  void _say(BuildContext context, String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }
}

class _Heading extends StatelessWidget {
  const _Heading({required this.title, required this.action, required this.icon, required this.onPressed});

  final String title;
  final String action;
  final IconData icon;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(child: Semantics(header: true, child: Text(title, style: Theme.of(context).textTheme.titleMedium))),
        TextButton.icon(onPressed: onPressed, icon: Icon(icon, size: 18), label: Text(action)),
      ],
    );
  }
}

class _None extends StatelessWidget {
  const _None();

  @override
  Widget build(BuildContext context) {
    return const Padding(
      padding: EdgeInsets.only(bottom: 4),
      child: Text('None yet', style: TextStyle(color: PurlnoteColors.plumMuted)),
    );
  }
}

/// A round swatch with a ball of yarn, standing in for a photo.
class _Swatch extends StatelessWidget {
  const _Swatch();

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 44,
      height: 44,
      decoration: BoxDecoration(color: PurlnoteColors.lilacMist, borderRadius: BorderRadius.circular(12)),
      child: const Icon(Icons.gesture, color: PurlnoteColors.plumGlow),
    );
  }
}

class _YarnRow extends StatelessWidget {
  const _YarnRow({required this.yarn, required this.onTap});

  final ProjectYarn yarn;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      contentPadding: EdgeInsets.zero,
      onTap: onTap,
      leading: const _Swatch(),
      title: Text(yarn.fullName, style: const TextStyle(fontWeight: FontWeight.w600)),
      subtitle: yarn.details == null ? null : Text(yarn.details!),
      trailing: yarn.stashId == null
          ? const Icon(Icons.chevron_right)
          : Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
              decoration: BoxDecoration(color: const Color(0xFFFBEBD2), borderRadius: BorderRadius.circular(6)),
              child: const Text(
                'STASH',
                style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: PurlnoteColors.brown),
              ),
            ),
    );
  }
}

/// Picks every needle or hook size used, from Ravelry's list.
class NeedlePickerSheet extends StatefulWidget {
  const NeedlePickerSheet({super.key, required this.session, required this.initial, required this.craft});

  final AppSession session;
  final List<NeedleSize> initial;

  /// "knitting" or "crochet": which list opens first.
  final String craft;

  @override
  State<NeedlePickerSheet> createState() => _NeedlePickerSheetState();
}

class _NeedlePickerSheetState extends State<NeedlePickerSheet> {
  late String _craft = widget.craft;
  late final List<NeedleSize> _chosen = [...widget.initial];
  final Map<String, Future<List<NeedleSize>>> _lists = {};

  Future<List<NeedleSize>> _list(String craft) => _lists[craft] ??= widget.session.needleSizes(craft);

  void _toggle(NeedleSize size) {
    setState(() {
      if (!_chosen.remove(size)) _chosen.add(size);
    });
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: MediaQuery.sizeOf(context).height * 0.85,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(child: Text('Needles', style: Theme.of(context).textTheme.headlineSmall)),
                TextButton(onPressed: () => Navigator.pop(context, _chosen), child: const Text('Done')),
              ],
            ),
            const SizedBox(height: 8),
            SegmentedButton<String>(
              segments: const [
                ButtonSegment(value: 'knitting', label: Text('Knitting needles')),
                ButtonSegment(value: 'crochet', label: Text('Crochet hooks')),
              ],
              selected: {_craft},
              showSelectedIcon: false,
              onSelectionChanged: (choice) => setState(() => _craft = choice.first),
            ),
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 8),
              child: Text('Pick every size you used.', style: TextStyle(color: PurlnoteColors.plumMuted)),
            ),
            Expanded(
              child: FutureBuilder<List<NeedleSize>>(
                future: _list(_craft),
                builder: (context, snapshot) {
                  final sizes = snapshot.data;
                  if (sizes == null) return const Center(child: CircularProgressIndicator());
                  return ListView(
                    children: [
                      for (final size in sizes)
                        CheckboxListTile(
                          value: _chosen.contains(size),
                          onChanged: (_) => _toggle(size),
                          title: Text(size.name),
                          contentPadding: EdgeInsets.zero,
                        ),
                    ],
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The yarn chosen in [YarnPickerSheet]: one from the stash, one from
/// Ravelry's yarn list, or a typed name.
class YarnPick {
  const YarnPick.stash(StashYarn this.stash) : yarn = null, name = null;
  const YarnPick.ravelry(YarnResult this.yarn) : stash = null, name = null;
  const YarnPick.named(String this.name) : stash = null, yarn = null;

  final StashYarn? stash;
  final YarnResult? yarn;
  final String? name;

  String get title {
    final fromStash = stash;
    if (fromStash != null) return _withCompany(fromStash.companyName, fromStash.name);
    final fromRavelry = yarn;
    if (fromRavelry != null) return _withCompany(fromRavelry.company, fromRavelry.name);
    return name ?? 'Yarn';
  }

  String? get subtitle {
    final fromStash = stash;
    if (fromStash != null) return ['From your stash', if (fromStash.colorway case final colour?) colour].join(' · ');
    final fromRavelry = yarn;
    if (fromRavelry == null) return null;
    return ['From all yarns', if (fromRavelry.weightName case final weight?) weight].join(' · ');
  }

  static String _withCompany(String? company, String name) {
    if (company == null || name.toLowerCase().startsWith(company.toLowerCase())) return name;
    return '$company $name';
  }
}

/// Chooses a yarn: from the stash first, then from all of Ravelry's yarns,
/// or by typing its name.
class YarnPickerSheet extends StatefulWidget {
  const YarnPickerSheet({super.key, required this.session, required this.project});

  final AppSession session;
  final Project project;

  @override
  State<YarnPickerSheet> createState() => _YarnPickerSheetState();
}

class _YarnPickerSheetState extends State<YarnPickerSheet> {
  late final List<StashYarn> _stash =
      widget.session.stash.where((yarn) => yarn.status == StashStatus.inStash).toList();
  late bool _onStash = _stash.isNotEmpty;
  final _search = TextEditingController();
  List<YarnResult>? _results;
  bool _searching = false;
  bool _searched = false;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _searchAll() async {
    final query = _search.text.trim();
    if (query.isEmpty) return;
    setState(() => _searching = true);
    final results = await widget.session.searchYarns(query);
    if (!mounted) return;
    setState(() {
      _results = results;
      _searching = false;
      _searched = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    final query = _search.text.trim().toLowerCase();
    final stash = _stash.where((yarn) {
      if (query.isEmpty) return true;
      final words = [yarn.name, yarn.companyName, yarn.colorway].whereType<String>();
      return words.any((word) => word.toLowerCase().contains(query));
    }).toList();

    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SizedBox(
        height: MediaQuery.sizeOf(context).height * 0.85,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('Add yarn', style: Theme.of(context).textTheme.headlineSmall),
              const SizedBox(height: 10),
              if (_stash.isNotEmpty)
                SegmentedButton<bool>(
                  segments: [
                    ButtonSegment(value: true, label: Text('My stash · ${_stash.length}')),
                    const ButtonSegment(value: false, label: Text('All yarns')),
                  ],
                  selected: {_onStash},
                  showSelectedIcon: false,
                  onSelectionChanged: (choice) => setState(() => _onStash = choice.first),
                ),
              const SizedBox(height: 10),
              TextField(
                controller: _search,
                textInputAction: TextInputAction.search,
                onChanged: (_) => setState(() => _searched = false),
                onSubmitted: (_) {
                  if (!_onStash) _searchAll();
                },
                decoration: InputDecoration(
                  prefixIcon: const Icon(Icons.search),
                  hintText: _onStash ? 'Search your stash' : 'Yarn or brand, such as Drops Air',
                  border: const OutlineInputBorder(),
                ),
              ),
              Expanded(child: _onStash ? _stashList(stash) : _allYarns()),
            ],
          ),
        ),
      ),
    );
  }

  Widget _stashList(List<StashYarn> stash) {
    return ListView(
      children: [
        for (final yarn in stash)
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const _Swatch(),
            title: Text(YarnPick.stash(yarn).title, style: const TextStyle(fontWeight: FontWeight.w600)),
            subtitle: yarn.colorway == null ? null : Text(yarn.colorway!),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.pop(context, YarnPick.stash(yarn)),
          ),
        if (stash.isEmpty)
          const Padding(
            padding: EdgeInsets.all(16),
            child: Text('Nothing in your stash matches.', style: TextStyle(color: PurlnoteColors.plumMuted)),
          ),
        TextButton(
          onPressed: () {
            setState(() => _onStash = false);
            _searchAll();
          },
          child: const Text('Not in your stash? Search all yarns'),
        ),
      ],
    );
  }

  Widget _allYarns() {
    final typed = _search.text.trim();
    final results = _results;
    final online = widget.session.connected;
    return ListView(
      children: [
        if (online && typed.isNotEmpty && !_searched)
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.search),
            title: Text('Search Ravelry for "$typed"'),
            onTap: _searchAll,
          ),
        if (_searching) const Padding(padding: EdgeInsets.all(16), child: Center(child: CircularProgressIndicator())),
        if (_searched && results == null)
          const Padding(
            padding: EdgeInsets.all(8),
            child: Text('Ravelry can\'t be reached right now.', style: TextStyle(color: PurlnoteColors.plumMuted)),
          ),
        if (_searched && results != null && results.isEmpty)
          const Padding(
            padding: EdgeInsets.all(8),
            child: Text('No yarns found.', style: TextStyle(color: PurlnoteColors.plumMuted)),
          ),
        for (final yarn in results ?? const <YarnResult>[])
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: yarn.photoUrl == null
                ? const _Swatch()
                : ClipRRect(
                    borderRadius: BorderRadius.circular(12),
                    child: Image.network(yarn.photoUrl!, width: 44, height: 44, fit: BoxFit.cover),
                  ),
            title: Text(YarnPick.ravelry(yarn).title, style: const TextStyle(fontWeight: FontWeight.w600)),
            subtitle: yarn.weightName == null ? null : Text(yarn.weightName!),
            onTap: () => Navigator.pop(context, YarnPick.ravelry(yarn)),
          ),
        if (typed.isNotEmpty)
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.edit_outlined),
            title: Text('Use "$typed" as the yarn name'),
            subtitle: online ? const Text('For a yarn that isn\'t on Ravelry') : null,
            onTap: () => Navigator.pop(context, YarnPick.named(typed)),
          ),
        if (typed.isEmpty)
          Padding(
            padding: const EdgeInsets.all(8),
            child: Text(
              online ? 'Type a yarn or brand to search Ravelry.' : 'Type the yarn\'s name.',
              style: const TextStyle(color: PurlnoteColors.plumMuted),
            ),
          ),
      ],
    );
  }
}

/// What the knitter filled in on [YarnAmountSheet].
class YarnAmount {
  const YarnAmount({this.colorway, this.skeins, this.grams, this.addToStash = false, this.remove = false});

  final String? colorway;
  final double? skeins;
  final double? grams;
  final bool addToStash;

  /// True when they chose to take the yarn off the project.
  final bool remove;
}

/// How much of a yarn was used: skeins, colourway and weight. Also used to
/// change or remove a yarn already on the project.
class YarnAmountSheet extends StatefulWidget {
  const YarnAmountSheet({
    super.key,
    required this.title,
    required this.saveLabel,
    this.subtitle,
    this.colorway,
    this.colorwayLocked = false,
    this.skeins,
    this.grams,
    this.offerStash = false,
    this.canRemove = false,
  });

  final String title;
  final String? subtitle;
  final String saveLabel;
  final String? colorway;

  /// A stash yarn's colourway comes from the stash entry.
  final bool colorwayLocked;
  final double? skeins;
  final double? grams;

  /// Shows "Also add to my stash", for a yarn from Ravelry's list.
  final bool offerStash;
  final bool canRemove;

  @override
  State<YarnAmountSheet> createState() => _YarnAmountSheetState();
}

class _YarnAmountSheetState extends State<YarnAmountSheet> {
  late double _skeins = widget.skeins ?? 1;
  late final _colorway = TextEditingController(text: widget.colorway ?? '');
  late final _grams = TextEditingController(text: widget.grams == null ? '' : _amount(widget.grams!));
  late bool _addToStash = widget.offerStash;

  static String _amount(double value) => value == value.roundToDouble() ? value.toInt().toString() : value.toString();

  @override
  void dispose() {
    _colorway.dispose();
    _grams.dispose();
    super.dispose();
  }

  void _save() {
    final colorway = _colorway.text.trim();
    Navigator.pop(
      context,
      YarnAmount(
        colorway: colorway.isEmpty ? null : colorway,
        skeins: _skeins > 0 ? _skeins : null,
        grams: double.tryParse(_grams.text.trim().replaceAll(',', '.')),
        addToStash: widget.offerStash && _addToStash,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                const _Swatch(),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(widget.title, style: text.titleLarge),
                      if (widget.subtitle != null)
                        Text(widget.subtitle!, style: const TextStyle(color: PurlnoteColors.plumMuted)),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 20),
            Row(
              children: [
                const Expanded(child: Text('Skeins used', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700))),
                IconButton.outlined(
                  tooltip: 'Half a skein less',
                  onPressed: _skeins <= 0 ? null : () => setState(() => _skeins -= 0.5),
                  icon: const Icon(Icons.remove),
                ),
                SizedBox(
                  width: 56,
                  child: Text(
                    _amount(_skeins),
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w800),
                  ),
                ),
                IconButton.filled(
                  tooltip: 'Half a skein more',
                  style: IconButton.styleFrom(
                    backgroundColor: PurlnoteColors.marigold,
                    foregroundColor: PurlnoteColors.plum,
                  ),
                  onPressed: () => setState(() => _skeins += 0.5),
                  icon: const Icon(Icons.add),
                ),
              ],
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _colorway,
              enabled: !widget.colorwayLocked,
              textCapitalization: TextCapitalization.sentences,
              decoration: InputDecoration(
                labelText: 'Colourway',
                helperText: widget.colorwayLocked ? 'From your stash' : null,
                border: const OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _grams,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(
                labelText: 'Weight used (optional)',
                suffixText: 'g',
                border: OutlineInputBorder(),
              ),
            ),
            if (widget.offerStash) ...[
              const SizedBox(height: 12),
              SwitchListTile(
                value: _addToStash,
                onChanged: (value) => setState(() => _addToStash = value),
                title: const Text('Also add to my stash'),
                subtitle: const Text('So it shows up next time you pick yarn.'),
                tileColor: PurlnoteColors.lilacMist,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
              ),
            ],
            const SizedBox(height: 20),
            FilledButton(onPressed: _save, child: Text(widget.saveLabel)),
            if (widget.canRemove)
              TextButton(
                onPressed: () => Navigator.pop(context, const YarnAmount(remove: true)),
                child: const Text('Remove from this project'),
              ),
          ],
        ),
      ),
    );
  }
}
