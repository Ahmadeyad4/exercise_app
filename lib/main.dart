import 'dart:convert';
import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player/video_player.dart';

void main() => runApp(const App());

const days = [
  'السبت',
  'الأحد',
  'الاثنين',
  'الثلاثاء',
  'الأربعاء',
  'الخميس',
  'الجمعة'
];

class Exercise {
  String id, name, notes;
  int day, sets, reps;
  String? video;
  bool done;

  Exercise({
    required this.id,
    required this.name,
    required this.day,
    this.sets = 3,
    this.reps = 10,
    this.notes = '',
    this.video,
    this.done = false,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'notes': notes,
        'day': day,
        'sets': sets,
        'reps': reps,
        'video': video,
        'done': done,
      };

  factory Exercise.fromJson(Map<String, dynamic> j) => Exercise(
        id: j['id'],
        name: j['name'],
        notes: j['notes'] ?? '',
        day: j['day'],
        sets: j['sets'] ?? 3,
        reps: j['reps'] ?? 10,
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
        colorSchemeSeed: Colors.deepOrange,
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

class _HomeState extends State<Home> with SingleTickerProviderStateMixin {
  late final TabController tabs;
  List<Exercise> items = [];
  SharedPreferences? prefs;
  int counter = 0;

  @override
  void initState() {
    super.initState();
    // Dart: Monday=1 ... Sunday=7 → فهرسنا يبدأ من السبت
    tabs = TabController(
      length: 7,
      vsync: this,
      initialIndex: (DateTime.now().weekday + 1) % 7,
    );
    load();
  }

  @override
  void dispose() {
    tabs.dispose();
    super.dispose();
  }

  Future<void> load() async {
    prefs = await SharedPreferences.getInstance();
    final s = prefs!.getString('items');
    if (s != null) {
      items = (jsonDecode(s) as List)
          .map((e) => Exercise.fromJson(e as Map<String, dynamic>))
          .toList();
    }
    if (mounted) setState(() {});
  }

  void save() {
    prefs?.setString('items', jsonEncode(items.map((e) => e.toJson()).toList()));
  }

  String newId() => '${DateTime.now().microsecondsSinceEpoch}_${counter++}';

  Future<void> openForm([Exercise? e]) async {
    final res = await Navigator.push<Object?>(
      context,
      MaterialPageRoute(
        builder: (_) => FormPage(exercise: e, day: tabs.index, newId: newId()),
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

  /// اختيار عدة فيديوهات دفعة واحدة، يتحول كل فيديو لتمرين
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
      const SnackBar(content: Text('تمت الإضافة، اضغط قلم التعديل لتغيير الاسم والتفاصيل')),
    );
  }

  Widget dayList(int d) {
    final list = items.where((x) => x.day == d).toList();
    if (list.isEmpty) {
      return const Center(child: Text('لا توجد تمارين لهذا اليوم\nاضغط + للإضافة',
          textAlign: TextAlign.center));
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
          subtitle: Text(
              '${e.sets} مجموعات × ${e.reps} تكرار${e.notes.isEmpty ? '' : '\n${e.notes}'}'),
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
            tooltip: 'إضافة عدة فيديوهات',
            icon: const Icon(Icons.video_library),
            onPressed: bulkImport,
          ),
        ],
        bottom: TabBar(
          controller: tabs,
          isScrollable: true,
          tabs: days.map((d) => Tab(text: d)).toList(),
        ),
      ),
      body: TabBarView(
        controller: tabs,
        children: List.generate(7, dayList),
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
  final int day;
  final String newId;
  const FormPage(
      {super.key, this.exercise, required this.day, required this.newId});

  @override
  State<FormPage> createState() => _FormPageState();
}

class _FormPageState extends State<FormPage> {
  late final name = TextEditingController(text: widget.exercise?.name ?? '');
  late final sets =
      TextEditingController(text: '${widget.exercise?.sets ?? 3}');
  late final reps =
      TextEditingController(text: '${widget.exercise?.reps ?? 10}');
  late final notes = TextEditingController(text: widget.exercise?.notes ?? '');
  late int day = widget.exercise?.day ?? widget.day;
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
        day: day,
        sets: int.tryParse(sets.text) ?? 3,
        reps: int.tryParse(reps.text) ?? 10,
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
                7, (i) => DropdownMenuItem(value: i, child: Text(days[i]))),
            onChanged: (v) => setState(() => day = v ?? day),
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
            const SizedBox(width: 12),
            Expanded(
              child: TextField(
                controller: reps,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                    labelText: 'التكرارات', border: OutlineInputBorder()),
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
