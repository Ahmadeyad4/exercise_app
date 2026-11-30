import 'dart:convert';
import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player/video_player.dart';

void main() => runApp(const App());

class Exercise {
  String id, name, group, reps, notes;
  int day, sets, rest;
  String? video;
  bool done;

  Exercise({
    required this.id,
    required this.name,
    required this.day,
    this.group = '',
    this.sets = 3,
    this.reps = '8-12',
    this.rest = 60,
    this.notes = '',
    this.video,
    this.done = false,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'group': group,
        'day': day,
        'sets': sets,
        'reps': reps,
        'rest': rest,
        'notes': notes,
        'video': video,
        'done': done,
      };

  factory Exercise.fromJson(Map<String, dynamic> j) => Exercise(
        id: j['id'],
        name: j['name'],
        group: j['group'] ?? '',
        day: j['day'] ?? 0,
        sets: j['sets'] ?? 3,
        reps: '${j['reps'] ?? '8-12'}',
        rest: j['rest'] ?? 60,
        notes: j['notes'] ?? '',
        video: j['video'],
        done: j['done'] ?? false,
      );
}

/// ينسخ الفيديو إلى مخزن التطبيق حتى يبقى موجوداً حتى لو حذفته من المعرض
Future<String> saveVideo(String src) async {
  final dir = await getApplicationDocumentsDirectory();
  final vd = Directory(p.join(dir.path, 'videos'));
  await vd.create(recursive: true);
  final dest = p.join(vd.path,
      '${DateTime.now().microsecondsSinceEpoch}${p.extension(src)}');
  await File(src).copy(dest);
  return dest;
}

class App extends StatelessWidget {
  const App({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'برنامج التمارين',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorSchemeSeed: Colors.deepPurple,
        useMaterial3: true,
      ),
      builder: (context, child) =>
          Directionality(textDirection: TextDirection.rtl, child: child!),
      home: const Home(),
    );
  }
}

class Home extends StatefulWidget {
  const Home({super.key});

  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> with TickerProviderStateMixin {
  late TabController tabs;
  List<Exercise> items = [];
  int dayCount = 8; // عدد أيام الدورة (تمرين + راحة)
  int current = 0; // اليوم الحالي في الدورة
  Map<int, String> titles = {}; // عنوان كل يوم مثل: صدر + بايسبس
  Set<int> restDays = {};
  SharedPreferences? prefs;
  int counter = 0;

  @override
  void initState() {
    super.initState();
    tabs = TabController(length: dayCount, vsync: this);
    load();
  }

  @override
  void dispose() {
    tabs.dispose();
    super.dispose();
  }

  void rebuildTabs(int index) {
    final old = tabs;
    tabs = TabController(
      length: dayCount,
      vsync: this,
      initialIndex: index.clamp(0, dayCount - 1),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
  }

  Future<void> load() async {
    prefs = await SharedPreferences.getInstance();
    final s = prefs!.getString('items');
    if (s != null) {
      items = (jsonDecode(s) as List)
          .map((e) => Exercise.fromJson(e as Map<String, dynamic>))
          .toList();
    }
    final st = prefs!.getString('settings');
    if (st != null) {
      final m = jsonDecode(st) as Map<String, dynamic>;
      dayCount = m['count'] ?? 8;
      current = m['current'] ?? 0;
      titles = ((m['titles'] as Map<String, dynamic>?) ?? {})
          .map((k, v) => MapEntry(int.parse(k), v as String));
      restDays = ((m['rest'] as List?) ?? []).map((e) => e as int).toSet();
    }
    if (current >= dayCount) current = 0;
    if (!mounted) return;
    setState(() => rebuildTabs(current));
  }

  void save() {
    prefs?.setString('items', jsonEncode(items.map((e) => e.toJson()).toList()));
  }

  void saveSettings() {
    prefs?.setString(
      'settings',
      jsonEncode({
        'count': dayCount,
        'current': current,
        'titles': titles.map((k, v) => MapEntry('$k', v)),
        'rest': restDays.toList(),
      }),
    );
  }

  String newId() => '${DateTime.now().microsecondsSinceEpoch}_${counter++}';

  String dayLabel(int d) =>
      'يوم ${d + 1}${titles[d] == null ? '' : ' — ${titles[d]}'}';

  Future<void> openForm([Exercise? e]) async {
    final res = await Navigator.push<Object?>(
      context,
      MaterialPageRoute(
        builder: (_) => FormPage(
          exercise: e,
          day: tabs.index,
          newId: newId(),
          dayCount: dayCount,
          dayLabel: dayLabel,
        ),
      ),
    );
    if (res is Exercise) {
      setState(() {
        final i = items.indexWhere((x) => x.id == res.id);
        if (i >= 0) {
          items[i] = res;
        } else {
          items.add(res);
        }
      });
      save();
    } else if (res == 'delete' && e != null) {
      try {
        if (e.video != null) File(e.video!).deleteSync();
      } catch (_) {}
      setState(() => items.removeWhere((x) => x.id == e.id));
      save();
    }
  }

  /// اختيار عدة فيديوهات دفعة واحدة، يتحول كل فيديو لتمرين في اليوم المفتوح
  Future<void> bulkImport() async {
    final r = await FilePicker.platform
        .pickFiles(type: FileType.video, allowMultiple: true);
    if (r == null) return;
    for (final f in r.files) {
      if (f.path == null) continue;
      final saved = await saveVideo(f.path!);
      items.add(Exercise(
        id: newId(),
        name: p.basenameWithoutExtension(f.path!),
        day: tabs.index,
        video: saved,
      ));
    }
    if (!mounted) return;
    setState(() {});
    save();
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
          content: Text('تمت الإضافة، اضغط قلم التعديل لتغيير الاسم والتفاصيل')),
    );
  }

  Future<void> askDayCount() async {
    final c = TextEditingController(text: '$dayCount');
    final v = await showDialog<int>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('عدد أيام الدورة'),
        content: TextField(
          controller: c,
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(
            helperText: 'كل الأيام بما فيها الراحة، مثلاً 8',
            helperMaxLines: 2,
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('إلغاء')),
          FilledButton(
              onPressed: () => Navigator.pop(context, int.tryParse(c.text)),
              child: const Text('حفظ')),
        ],
      ),
    );
    if (v == null || v < 1 || v > 30) return;
    setState(() {
      final idx = tabs.index;
      dayCount = v;
      if (current >= v) current = 0;
      rebuildTabs(idx);
    });
    saveSettings();
  }

  Future<void> editTitle(int d) async {
    final c = TextEditingController(text: titles[d] ?? '');
    final v = await showDialog<String>(
      context: context,
      builder: (_) => AlertDialog(
        title: Text('عنوان يوم ${d + 1}'),
        content: TextField(
          controller: c,
          decoration: const InputDecoration(helperText: 'مثال: صدر + بايسبس'),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('إلغاء')),
          FilledButton(
              onPressed: () => Navigator.pop(context, c.text.trim()),
              child: const Text('حفظ')),
        ],
      ),
    );
    if (v == null) return;
    setState(() {
      if (v.isEmpty) {
        titles.remove(d);
      } else {
        titles[d] = v;
      }
    });
    saveSettings();
  }

  /// ينهي اليوم الحالي: يصفّر علامات المنجز وينتقل لليوم التالي بالدورة
  Future<void> finishDay() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: Text('إنهاء يوم ${current + 1}؟'),
        content: const Text('تتصفّر علامات المنجز لهذا اليوم وننتقل لليوم التالي.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('إلغاء')),
          FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('إنهاء')),
        ],
      ),
    );
    if (ok != true) return;
    setState(() {
      for (final e in items.where((x) => x.day == current)) {
        e.done = false;
      }
      current = (current + 1) % dayCount;
    });
    tabs.animateTo(current);
    save();
    saveSettings();
  }

  Widget dayPage(int d) {
    final isRest = restDays.contains(d);
    final list = items.where((x) => x.day == d).toList();
    return Column(
      children: [
        Card(
          margin: const EdgeInsets.fromLTRB(12, 12, 12, 4),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
            child: Column(
              children: [
                Row(children: [
                  Expanded(
                    child: Text(
                      titles[d] ?? 'اليوم ${d + 1}',
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                  ),
                  IconButton(
                    tooltip: 'تعديل العنوان',
                    icon: const Icon(Icons.edit),
                    onPressed: () => editTitle(d),
                  ),
                ]),
                Row(children: [
                  if (current == d)
                    const Chip(
                        avatar: Icon(Icons.flag, size: 18),
                        label: Text('اليوم الحالي'))
                  else
                    TextButton(
                      onPressed: () {
                        setState(() => current = d);
                        saveSettings();
                      },
                      child: const Text('اجعله اليوم الحالي'),
                    ),
                  const Spacer(),
                  const Text('يوم راحة'),
                  Switch(
                    value: isRest,
                    onChanged: (v) {
                      setState(() {
                        if (v) {
                          restDays.add(d);
                        } else {
                          restDays.remove(d);
                        }
                      });
                      saveSettings();
                    },
                  ),
                ]),
              ],
            ),
          ),
        ),
        Expanded(child: isRest ? restView() : exerciseList(d, list)),
      ],
    );
  }

  Widget restView() => const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.bedtime, size: 64),
            SizedBox(height: 12),
            Text('راحة كاملة أو مشي خفيف 20-30 دقيقة',
                textAlign: TextAlign.center),
          ],
        ),
      );

  Widget exerciseList(int d, List<Exercise> list) {
    if (list.isEmpty) {
      return const Center(
        child: Text('لا توجد تمارين لهذا اليوم\nاضغط + للإضافة',
            textAlign: TextAlign.center),
      );
    }
    return ReorderableListView.builder(
      padding: const EdgeInsets.only(bottom: 90),
      itemCount: list.length,
      onReorder: (o, n) {
        if (n > o) n--;
        final it = list.removeAt(o);
        list.insert(n, it);
        setState(() => items = [...items.where((x) => x.day != d), ...list]);
        save();
      },
      itemBuilder: (_, i) {
        final e = list[i];
        final info = [
          if (e.group.isNotEmpty) e.group,
          '${e.sets} × ${e.reps}',
          'راحة ${e.rest}ث',
        ].join(' • ');
        return ListTile(
          key: ValueKey(e.id),
          leading: Checkbox(
            value: e.done,
            onChanged: (v) {
              setState(() => e.done = v ?? false);
              save();
            },
          ),
          title: Text(
            e.name,
            style: TextStyle(
              decoration: e.done ? TextDecoration.lineThrough : null,
            ),
          ),
          subtitle: Text(e.notes.isEmpty ? info : '$info\n${e.notes}'),
          isThreeLine: e.notes.isNotEmpty,
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (e.video != null)
                IconButton(
                  icon: const Icon(Icons.play_circle_fill, size: 32),
                  onPressed: () => Navigator.push(
                    context,
                    MaterialPageRoute(
                        builder: (_) => VideoPage(path: e.video!, title: e.name)),
                  ),
                ),
              IconButton(
                icon: const Icon(Icons.edit),
                onPressed: () => openForm(e),
              ),
              const SizedBox(width: 24), // مساحة لمقبض السحب
            ],
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('برنامج التمارين'),
        actions: [
          IconButton(
            tooltip: 'إضافة عدة فيديوهات لهذا اليوم',
            icon: const Icon(Icons.video_library),
            onPressed: bulkImport,
          ),
          PopupMenuButton<String>(
            onSelected: (v) {
              if (v == 'finish') finishDay();
              if (v == 'count') askDayCount();
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'finish', child: Text('إنهاء اليوم الحالي')),
              PopupMenuItem(value: 'count', child: Text('عدد أيام الدورة')),
            ],
          ),
        ],
        bottom: TabBar(
          controller: tabs,
          isScrollable: true,
          tabs: List.generate(
            dayCount,
            (i) => Tab(text: current == i ? '● يوم ${i + 1}' : 'يوم ${i + 1}'),
          ),
        ),
      ),
      body: TabBarView(
        controller: tabs,
        children: List.generate(dayCount, dayPage),
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => openForm(),
        icon: const Icon(Icons.add),
        label: const Text('تمرين'),
      ),
    );
  }
}

class FormPage extends StatefulWidget {
  final Exercise? exercise;
  final int day, dayCount;
  final String newId;
  final String Function(int) dayLabel;
  const FormPage({
    super.key,
    this.exercise,
    required this.day,
    required this.newId,
    required this.dayCount,
    required this.dayLabel,
  });

  @override
  State<FormPage> createState() => _FormPageState();
}

class _FormPageState extends State<FormPage> {
  late final name = TextEditingController(text: widget.exercise?.name ?? '');
  late final group = TextEditingController(text: widget.exercise?.group ?? '');
  late final sets =
      TextEditingController(text: '${widget.exercise?.sets ?? 3}');
  late final reps =
      TextEditingController(text: widget.exercise?.reps ?? '8-12');
  late final rest =
      TextEditingController(text: '${widget.exercise?.rest ?? 60}');
  late final notes = TextEditingController(text: widget.exercise?.notes ?? '');
  late int day = (widget.exercise?.day ?? widget.day).clamp(0, widget.dayCount - 1);
  late String? video = widget.exercise?.video;
  bool busy = false;

  Future<void> pick() async {
    final r = await FilePicker.platform.pickFiles(type: FileType.video);
    final path = r?.files.single.path;
    if (path == null) return;
    setState(() => busy = true);
    final saved = await saveVideo(path);
    if (!mounted) return;
    setState(() {
      video = saved;
      busy = false;
    });
  }

  void submit() {
    if (name.text.trim().isEmpty) return;
    Navigator.pop(
      context,
      Exercise(
        id: widget.exercise?.id ?? widget.newId,
        name: name.text.trim(),
        group: group.text.trim(),
        day: day,
        sets: int.tryParse(sets.text) ?? 3,
        reps: reps.text.trim().isEmpty ? '8-12' : reps.text.trim(),
        rest: int.tryParse(rest.text) ?? 60,
        notes: notes.text.trim(),
        video: video,
        done: widget.exercise?.done ?? false,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final editing = widget.exercise != null;
    return Scaffold(
      appBar: AppBar(
        title: Text(editing ? 'تعديل التمرين' : 'تمرين جديد'),
        actions: [
          if (editing)
            IconButton(
              icon: const Icon(Icons.delete),
              onPressed: () => Navigator.pop(context, 'delete'),
            ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          TextField(
            controller: name,
            decoration: const InputDecoration(
                labelText: 'اسم التمرين', border: OutlineInputBorder()),
          ),
          const SizedBox(height: 12),
          DropdownButtonFormField<int>(
            value: day,
            decoration: const InputDecoration(
                labelText: 'اليوم', border: OutlineInputBorder()),
            items: List.generate(
              widget.dayCount,
              (i) => DropdownMenuItem(value: i, child: Text(widget.dayLabel(i))),
            ),
            onChanged: (v) => setState(() => day = v ?? day),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: group,
            decoration: const InputDecoration(
              labelText: 'العضلة / القسم (اختياري)',
              helperText: 'مثال: الصدر، الظهر، الأكتاف',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          Row(children: [
            Expanded(
              child: TextField(
                controller: sets,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                    labelText: 'المجموعات', border: OutlineInputBorder()),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: TextField(
                controller: reps,
                decoration: const InputDecoration(
                    labelText: 'التكرارات', hintText: '8-12', border: OutlineInputBorder()),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: TextField(
                controller: rest,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                    labelText: 'الراحة (ث)', border: OutlineInputBorder()),
              ),
            ),
          ]),
          const SizedBox(height: 12),
          TextField(
            controller: notes,
            maxLines: 3,
            decoration: const InputDecoration(
                labelText: 'ملاحظات', border: OutlineInputBorder()),
          ),
          const SizedBox(height: 16),
          OutlinedButton.icon(
            onPressed: busy ? null : pick,
            icon: busy
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.video_file),
            label: Text(video == null ? 'اختيار فيديو الشرح' : 'تغيير الفيديو'),
          ),
          if (video != null)
            const Padding(
              padding: EdgeInsets.only(top: 8),
              child: Text('✓ تم ربط فيديو بهذا التمرين'),
            ),
          const SizedBox(height: 24),
          FilledButton(onPressed: busy ? null : submit, child: const Text('حفظ')),
        ],
      ),
    );
  }
}

class VideoPage extends StatefulWidget {
  final String path, title;
  const VideoPage({super.key, required this.path, required this.title});

  @override
  State<VideoPage> createState() => _VideoPageState();
}

class _VideoPageState extends State<VideoPage> {
  late final VideoPlayerController c;
  bool ready = false;

  @override
  void initState() {
    super.initState();
    c = VideoPlayerController.file(File(widget.path))
      ..initialize().then((_) {
        if (!mounted) return;
        setState(() => ready = true);
        c.setLooping(true);
        c.play();
      });
  }

  @override
  void dispose() {
    c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(widget.title)),
      body: ready
          ? Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                AspectRatio(
                    aspectRatio: c.value.aspectRatio, child: VideoPlayer(c)),
                VideoProgressIndicator(c, allowScrubbing: true),
              ],
            )
          : const Center(child: CircularProgressIndicator()),
      floatingActionButton: ready
          ? FloatingActionButton(
              onPressed: () =>
                  setState(() => c.value.isPlaying ? c.pause() : c.play()),
              child: Icon(c.value.isPlaying ? Icons.pause : Icons.play_arrow),
            )
          : null,
    );
  }
}
