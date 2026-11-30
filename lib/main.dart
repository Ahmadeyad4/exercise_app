import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player/video_player.dart';

void main() => runApp(const App());

// ───────────────────────── النماذج ─────────────────────────

String fmtNum(double v) =>
    v == v.roundToDouble() ? v.toInt().toString() : v.toString();

String todayStr() => DateTime.now().toIso8601String().substring(0, 10);

/// يوحّد اسم التمرين للمقارنة (يتجاهل المسافات الزائدة وحالة الأحرف)
String normName(String s) =>
    s.trim().replaceAll(RegExp(r'\s+'), ' ').toLowerCase();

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

/// مجموعة واحدة: وزن × تكرارات
class SetLog {
  double w;
  int r;
  SetLog(this.w, this.r);

  Map<String, dynamic> toJson() => {'w': w, 'r': r};

  factory SetLog.fromJson(Map<String, dynamic> j) =>
      SetLog((j['w'] as num).toDouble(), (j['r'] as num).toInt());
}

/// تسجيل يوم واحد لتمرين واحد
class LogEntry {
  String date;
  List<SetLog> sets;
  LogEntry(this.date, this.sets);

  Map<String, dynamic> toJson() =>
      {'date': date, 'sets': sets.map((s) => s.toJson()).toList()};

  factory LogEntry.fromJson(Map<String, dynamic> j) => LogEntry(
        j['date'],
        (j['sets'] as List)
            .map((e) => SetLog.fromJson(Map<String, dynamic>.from(e as Map)))
            .toList(),
      );

  String get summary =>
      sets.map((s) => '${fmtNum(s.w)}×${s.r}').join('   ');
}

const bodyMetrics = {
  'weight': 'الوزن (كغ)',
  'waist': 'الخصر (سم)',
  'chest': 'الصدر (سم)',
  'arm': 'الذراع (سم)',
};

const bodyShort = {
  'weight': 'الوزن',
  'waist': 'الخصر',
  'chest': 'الصدر',
  'arm': 'الذراع',
};

class BodyEntry {
  String date;
  Map<String, double> v;
  BodyEntry(this.date, this.v);

  Map<String, dynamic> toJson() => {'date': date, 'v': v};

  factory BodyEntry.fromJson(Map<String, dynamic> j) => BodyEntry(
        j['date'],
        (j['v'] as Map)
            .map((k, x) => MapEntry(k as String, (x as num).toDouble())),
      );
}

// ───────────────────────── التحديث من GitHub ─────────────────────────

// تُمرَّر من ملف البناء عبر --dart-define
const appVersion = String.fromEnvironment('APP_VERSION', defaultValue: '0.0.0.0');
const githubRepo = String.fromEnvironment('GITHUB_REPO', defaultValue: '');

List<int> parseVer(String v) {
  final parts = v.replaceFirst(RegExp(r'^[vV]'), '').split('.');
  return List.generate(4, (i) => i < parts.length ? int.tryParse(parts[i]) ?? 0 : 0);
}

bool isNewer(String a, String b) {
  final x = parseVer(a), y = parseVer(b);
  for (var i = 0; i < 4; i++) {
    if (x[i] != y[i]) return x[i] > y[i];
  }
  return false;
}

class UpdateInfo {
  final String version, url;
  UpdateInfo(this.version, this.url);
}

/// يجيب آخر نسخة منشورة في Releases (يحتاج الـ Repository يكون عام Public)
Future<UpdateInfo?> fetchLatest() async {
  if (githubRepo.isEmpty) throw 'norepo';
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
  try {
    final req = await client.getUrl(
        Uri.parse('https://api.github.com/repos/$githubRepo/releases/latest'));
    req.headers.set('Accept', 'application/vnd.github+json');
    req.headers.set('User-Agent', 'exercise-app');
    final res = await req.close();
    if (res.statusCode == 404) throw 'notfound';
    if (res.statusCode != 200) throw 'http ${res.statusCode}';
    final j = jsonDecode(await res.transform(utf8.decoder).join())
        as Map<String, dynamic>;
    final tag = (j['tag_name'] as String).replaceFirst(RegExp(r'^[vV]'), '');
    for (final a in (j['assets'] as List)) {
      if ((a['name'] as String).endsWith('.apk')) {
        return UpdateInfo(tag, a['browser_download_url'] as String);
      }
    }
    return null;
  } finally {
    client.close();
  }
}

Future<String> downloadApk(String url, void Function(double) onProgress) async {
  final dir = await getTemporaryDirectory();
  final path = p.join(dir.path, 'update.apk');
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
  try {
    final req = await client.getUrl(Uri.parse(url));
    req.headers.set('User-Agent', 'exercise-app');
    final res = await req.close();
    if (res.statusCode != 200) throw 'http ${res.statusCode}';
    final total = res.contentLength;
    final sink = File(path).openWrite();
    var got = 0;
    await for (final chunk in res) {
      sink.add(chunk);
      got += chunk.length;
      if (total > 0) onProgress(got / total);
    }
    await sink.close();
    return path;
  } finally {
    client.close();
  }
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

// ───────────────────────── التطبيق ─────────────────────────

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
  Map<String, List<LogEntry>> logs = {}; // سجل الأوزان لكل تمرين
  SharedPreferences? prefs;
  int counter = 0;

  @override
  void initState() {
    super.initState();
    tabs = TabController(length: dayCount, vsync: this);
    load().then((_) {
      if (mounted) checkUpdate(silent: true);
    });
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

  void snack(String m) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));
  }

  Future<bool> confirm(String title, String msg, String okText) async {
    final r = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: Text(title),
        content: Text(msg),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('إلغاء')),
          FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(okText)),
        ],
      ),
    );
    return r == true;
  }

  Future<T> withBusy<T>(String msg, Future<T> Function() fn) async {
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => PopScope(
        canPop: false,
        child: AlertDialog(
          content: Row(children: [
            const CircularProgressIndicator(),
            const SizedBox(width: 16),
            Expanded(child: Text(msg)),
          ]),
        ),
      ),
    );
    try {
      return await fn();
    } finally {
      if (mounted) Navigator.of(context, rootNavigator: true).pop();
    }
  }

  // ───── التخزين ─────

  Future<void> load() async {
    prefs = await SharedPreferences.getInstance();
    items = [];
    dayCount = 8;
    current = 0;
    titles = {};
    restDays = {};
    logs = {};

    final s = prefs!.getString('items');
    if (s != null) {
      items = (jsonDecode(s) as List)
          .map((e) => Exercise.fromJson(Map<String, dynamic>.from(e as Map)))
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
    final ls = prefs!.getString('logs');
    if (ls != null) {
      logs = (jsonDecode(ls) as Map<String, dynamic>).map(
        (k, v) => MapEntry(
          k,
          (v as List)
              .map((e) => LogEntry.fromJson(Map<String, dynamic>.from(e as Map)))
              .toList(),
        ),
      );
    }
    if (current >= dayCount) current = 0;
    if (!mounted) return;
    setState(() => rebuildTabs(current));
  }

  void save() {
    prefs?.setString('items', jsonEncode(items.map((e) => e.toJson()).toList()));
  }

  void saveLogs() {
    prefs?.setString(
      'logs',
      jsonEncode(logs.map((k, v) => MapEntry(k, v.map((e) => e.toJson()).toList()))),
    );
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

  // ───── التمارين ─────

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
          all: items,
        ),
      ),
    );
    if (res is Exercise) {
      final old = e?.video;
      setState(() {
        final i = items.indexWhere((x) => x.id == res.id);
        if (i >= 0) {
          items[i] = res;
        } else {
          items.add(res);
        }
        // أي تمرين بنفس الاسم وبدون فيديو ياخذ نفس الفيديو
        if (res.video != null) {
          final k = normName(res.name);
          for (final x in items) {
            if (x.id != res.id && x.video == null && normName(x.name) == k) {
              x.video = res.video;
            }
          }
        }
      });
      // احذف الملف القديم فقط إذا ما عاد يستخدمه أي تمرين
      if (old != null && old != res.video && !items.any((x) => x.video == old)) {
        try {
          File(old).deleteSync();
        } catch (_) {}
      }
      save();
    } else if (res == 'delete' && e != null) {
      setState(() {
        items.removeWhere((x) => x.id == e.id);
        logs.remove(e.id);
      });
      // لا تحذف الفيديو إذا تمرين ثاني يستخدمه
      final v = e.video;
      if (v != null && !items.any((x) => x.video == v)) {
        try {
          File(v).deleteSync();
        } catch (_) {}
      }
      save();
      saveLogs();
    }
  }

  void openLog(Exercise e) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => LogPage(
          exercise: e,
          entries: List.of(logs[e.id] ?? []),
          onChanged: (list) {
            setState(() => logs[e.id] = list);
            saveLogs();
          },
        ),
      ),
    );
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
    snack('تمت الإضافة، اضغط قلم التعديل لتغيير الاسم والتفاصيل');
  }

  // ───── الدورة ─────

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
    final ok = await confirm('إنهاء يوم ${current + 1}؟',
        'تتصفّر علامات المنجز لهذا اليوم وننتقل لليوم التالي.', 'إنهاء');
    if (!ok) return;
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

  // ───── التحديث ─────

  Future<void> checkUpdate({bool silent = false}) async {
    try {
      final info = await fetchLatest();
      if (!mounted) return;
      if (info == null || !isNewer(info.version, appVersion)) {
        if (!silent) snack('أنت على آخر نسخة ($appVersion)');
        return;
      }
      final ok = await confirm(
        'نسخة جديدة ${info.version}',
        'نسختك الحالية $appVersion.\nتريد تنزيلها وتثبيتها؟ بياناتك وفيديوهاتك تبقى.',
        'تحديث',
      );
      if (!ok) return;
      await installUpdate(info.url);
    } catch (e) {
      if (silent) return;
      if (e == 'notfound') {
        snack('ما لقيت نسخ منشورة. تأكد أن الـ Repository عام (Public)');
      } else {
        snack('تعذّر التحقق من التحديث، تأكد من الإنترنت');
      }
    }
  }

  Future<void> installUpdate(String url) async {
    final progress = ValueNotifier<double>(0);
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => PopScope(
        canPop: false,
        child: AlertDialog(
          title: const Text('جاري تنزيل التحديث'),
          content: ValueListenableBuilder<double>(
            valueListenable: progress,
            builder: (_, v, __) => Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                LinearProgressIndicator(value: v > 0 ? v : null),
                const SizedBox(height: 8),
                Text('${(v * 100).toInt()}%'),
              ],
            ),
          ),
        ),
      ),
    );
    String path;
    try {
      path = await downloadApk(url, (v) => progress.value = v);
    } catch (_) {
      if (mounted) Navigator.of(context, rootNavigator: true).pop();
      snack('فشل تنزيل التحديث');
      return;
    }
    if (!mounted) return;
    Navigator.of(context, rootNavigator: true).pop();
    final r = await OpenFilex.open(path,
        type: 'application/vnd.android.package-archive');
    if (r.type != ResultType.done) {
      snack('اسمح للتطبيق بتثبيت التطبيقات من الإعدادات، ثم جرّب التحديث مرة ثانية');
    }
  }

  // ───── النسخة الاحتياطية ─────
  // صيغة الملف: [8 بايت: طول المانيفست][المانيفست JSON][فيديو 1][فيديو 2]...

  Future<void> backup() async {
    save();
    saveLogs();
    saveSettings();
    try {
      final path = await withBusy<String>('جاري تجهيز النسخة...', () async {
        final tmp = await getTemporaryDirectory();
        final out = p.join(tmp.path, 'exercise_backup_${todayStr()}.exbak');
        final names = <String>{};
        final paths = <String>[];
        final vids = <Map<String, dynamic>>[];
        final list = items.map((e) {
          final j = e.toJson();
          final v = e.video;
          if (v != null && File(v).existsSync()) {
            final n = p.basename(v);
            if (names.add(n)) {
              paths.add(v);
              vids.add({'name': n, 'size': File(v).lengthSync()});
            }
            j['video'] = n;
          } else {
            j['video'] = null;
          }
          return j;
        }).toList();
        final manifest = {
          'app': 'exercise_app',
          'v': 1,
          'items': list,
          'settings': prefs?.getString('settings'),
          'logs': prefs?.getString('logs'),
          'body': prefs?.getString('body'),
          'videos': vids,
        };
        final mb = utf8.encode(jsonEncode(manifest));
        final head = ByteData(8)..setUint64(0, mb.length);
        final sink = File(out).openWrite();
        sink.add(head.buffer.asUint8List());
        sink.add(mb);
        for (final v in paths) {
          await sink.addStream(File(v).openRead());
        }
        await sink.close();
        return out;
      });
      await Share.shareXFiles([XFile(path)],
          text: 'نسخة احتياطية - برنامج التمارين');
    } catch (e) {
      snack('فشل إنشاء النسخة: $e');
    }
  }

  Future<void> restore() async {
    final r = await FilePicker.platform.pickFiles(type: FileType.any);
    final src = r?.files.single.path;
    if (src == null) return;
    final ok = await confirm(
      'استرجاع نسخة احتياطية',
      'سيتم استبدال كل البيانات الحالية (الجدول والفيديوهات والسجلات). متأكد؟',
      'استرجاع',
    );
    if (!ok) return;
    try {
      await withBusy<void>('جاري الاسترجاع...', () => doRestore(src));
      await load();
      snack('تم الاسترجاع بنجاح');
    } catch (e) {
      snack('الملف غير صالح أو فشل الاسترجاع');
    }
  }

  Future<void> doRestore(String src) async {
    final raf = await File(src).open();
    try {
      final head = await raf.read(8);
      if (head.length < 8) throw 'bad file';
      final mlen = ByteData.sublistView(head).getUint64(0);
      if (mlen <= 0 || mlen > 50 * 1024 * 1024) throw 'bad file';
      final manifest =
          jsonDecode(utf8.decode(await raf.read(mlen))) as Map<String, dynamic>;
      if (manifest['app'] != 'exercise_app') throw 'bad file';

      final docs = await getApplicationDocumentsDirectory();
      final tmpDir = Directory(p.join(docs.path, 'videos_restore'));
      if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
      await tmpDir.create(recursive: true);

      for (final v in (manifest['videos'] as List)) {
        final name = p.basename(v['name'] as String);
        var remaining = v['size'] as int;
        final sink = File(p.join(tmpDir.path, name)).openWrite();
        while (remaining > 0) {
          final chunk = await raf.read(min(remaining, 1 << 20));
          if (chunk.isEmpty) {
            await sink.close();
            throw 'truncated';
          }
          sink.add(chunk);
          remaining -= chunk.length;
        }
        await sink.close();
      }

      // استبدال مجلد الفيديوهات بعد نجاح النسخ فقط
      final vd = Directory(p.join(docs.path, 'videos'));
      if (vd.existsSync()) vd.deleteSync(recursive: true);
      await tmpDir.rename(vd.path);

      final newItems = (manifest['items'] as List).map((e) {
        final j = Map<String, dynamic>.from(e as Map);
        final v = j['video'];
        j['video'] = v == null ? null : p.join(vd.path, v as String);
        return j;
      }).toList();

      final pr = await SharedPreferences.getInstance();
      await pr.setString('items', jsonEncode(newItems));
      for (final k in ['settings', 'logs', 'body']) {
        final s = manifest[k];
        if (s is String) {
          await pr.setString(k, s);
        } else {
          await pr.remove(k);
        }
      }
    } finally {
      await raf.close();
    }
  }

  // ───── الواجهة ─────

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

  LogEntry? lastLog(String id) {
    final l = logs[id];
    if (l == null || l.isEmpty) return null;
    return l.last;
  }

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
        final last = lastLog(e.id);
        final lines = <String>[
          [
            if (e.group.isNotEmpty) e.group,
            '${e.sets} × ${e.reps}',
            'راحة ${e.rest}ث',
          ].join(' • '),
          if (e.notes.isNotEmpty) e.notes,
          if (last != null) 'آخر مرة: ${last.summary}',
        ];
        return ListTile(
          key: ValueKey(e.id),
          onTap: () => openLog(e),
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
          subtitle: Text(lines.join('\n')),
          isThreeLine: lines.length > 2,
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
              switch (v) {
                case 'finish':
                  finishDay();
                  break;
                case 'count':
                  askDayCount();
                  break;
                case 'body':
                  Navigator.push(context,
                      MaterialPageRoute(builder: (_) => const BodyPage()));
                  break;
                case 'backup':
                  backup();
                  break;
                case 'restore':
                  restore();
                  break;
                case 'update':
                  checkUpdate();
                  break;
              }
            },
            itemBuilder: (_) => [
              const PopupMenuItem(value: 'finish', child: Text('إنهاء اليوم الحالي')),
              PopupMenuItem(value: 'count', child: Text('عدد أيام الدورة')),
              PopupMenuItem(value: 'body', child: Text('الوزن والقياسات')),
              PopupMenuItem(
                  value: 'backup', child: Text('نسخة احتياطية (حفظ/مشاركة)')),
              const PopupMenuItem(
                  value: 'restore', child: Text('استرجاع نسخة احتياطية')),
              PopupMenuItem(
                  value: 'update',
                  child: Text('التحقق من التحديثات (النسخة $appVersion)')),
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

// ───────────────────────── نموذج إضافة/تعديل تمرين ─────────────────────────

class FormPage extends StatefulWidget {
  final Exercise? exercise;
  final int day, dayCount;
  final String newId;
  final String Function(int) dayLabel;
  final List<Exercise> all;
  const FormPage({
    super.key,
    this.exercise,
    required this.day,
    required this.newId,
    required this.dayCount,
    required this.dayLabel,
    required this.all,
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
  late int day =
      (widget.exercise?.day ?? widget.day).clamp(0, widget.dayCount - 1);
  late String? video = widget.exercise?.video;
  bool busy = false;
  bool autoLinked = false; // الفيديو انربط تلقائياً من تمرين بنفس الاسم
  String? linkedFrom;

  @override
  void initState() {
    super.initState();
    name.addListener(tryLink);
    tryLink();
  }

  void tryLink() {
    // إذا الفيديو مختار يدوياً أو موجود أصلاً للتمرين، لا نغيّره
    if (video != null && !autoLinked) return;
    final key = normName(name.text);
    Exercise? match;
    if (key.isNotEmpty) {
      for (final x in widget.all) {
        if (x.id == widget.exercise?.id) continue;
        if (x.video != null && normName(x.name) == key) {
          match = x;
          break;
        }
      }
    }
    final m = match;
    if (m != null) {
      if (video != m.video || !autoLinked) {
        setState(() {
          video = m.video;
          autoLinked = true;
          linkedFrom = widget.dayLabel(m.day);
        });
      }
    } else if (autoLinked) {
      setState(() {
        video = null;
        autoLinked = false;
        linkedFrom = null;
      });
    }
  }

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
      autoLinked = false;
      linkedFrom = null;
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
                    labelText: 'التكرارات',
                    hintText: '8-12',
                    border: OutlineInputBorder()),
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
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(autoLinked
                  ? '✓ تم ربط الفيديو تلقائياً من تمرين بنفس الاسم ($linkedFrom)'
                  : '✓ تم ربط فيديو بهذا التمرين'),
            ),
          const SizedBox(height: 24),
          FilledButton(onPressed: busy ? null : submit, child: const Text('حفظ')),
        ],
      ),
    );
  }
}

// ───────────────────────── تسجيل الأوزان ─────────────────────────

class LogPage extends StatefulWidget {
  final Exercise exercise;
  final List<LogEntry> entries;
  final void Function(List<LogEntry>) onChanged;
  const LogPage({
    super.key,
    required this.exercise,
    required this.entries,
    required this.onChanged,
  });

  @override
  State<LogPage> createState() => _LogPageState();
}

class _LogPageState extends State<LogPage> {
  late List<LogEntry> entries = List.of(widget.entries);
  final List<TextEditingController> wc = [];
  final List<TextEditingController> rc = [];

  @override
  void initState() {
    super.initState();
    final last = entries.isEmpty ? null : entries.last;
    for (var i = 0; i < widget.exercise.sets; i++) {
      SetLog? s;
      if (last != null && last.sets.isNotEmpty) {
        s = last.sets[i < last.sets.length ? i : last.sets.length - 1];
      }
      wc.add(TextEditingController(text: s == null ? '' : fmtNum(s.w)));
      rc.add(TextEditingController(text: s == null ? '' : '${s.r}'));
    }
  }

  @override
  void dispose() {
    for (final c in [...wc, ...rc]) {
      c.dispose();
    }
    super.dispose();
  }

  void addSet() {
    setState(() {
      wc.add(TextEditingController(text: wc.isEmpty ? '' : wc.last.text));
      rc.add(TextEditingController(text: rc.isEmpty ? '' : rc.last.text));
    });
  }

  void save() {
    final sets = <SetLog>[];
    for (var i = 0; i < wc.length; i++) {
      final w = double.tryParse(wc[i].text.trim().replaceAll(',', '.'));
      final r = int.tryParse(rc[i].text.trim());
      if (w != null && r != null) sets.add(SetLog(w, r));
    }
    if (sets.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('اكتب الوزن والتكرارات لمجموعة واحدة على الأقل')));
      return;
    }
    final today = todayStr();
    setState(() {
      final i = entries.indexWhere((e) => e.date == today);
      if (i >= 0) {
        entries[i] = LogEntry(today, sets);
      } else {
        entries.add(LogEntry(today, sets));
      }
    });
    widget.onChanged(List.of(entries));
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('تم الحفظ ✓')));
  }

  void deleteEntry(LogEntry e) {
    setState(() => entries.remove(e));
    widget.onChanged(List.of(entries));
  }

  double? bestWeight() {
    double? best;
    for (final e in entries) {
      for (final s in e.sets) {
        if (best == null || s.w > best) best = s.w;
      }
    }
    return best;
  }

  @override
  Widget build(BuildContext context) {
    final ex = widget.exercise;
    final today = todayStr();
    LogEntry? prev;
    for (final e in entries) {
      if (e.date != today) prev = e;
    }
    final best = bestWeight();
    final history = entries.reversed.toList();

    return Scaffold(
      appBar: AppBar(
        title: Text(ex.name),
        actions: [
          if (ex.video != null)
            IconButton(
              tooltip: 'فيديو الشرح',
              icon: const Icon(Icons.play_circle_fill),
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(
                    builder: (_) => VideoPage(path: ex.video!, title: ex.name)),
              ),
            ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('الهدف: ${ex.sets} × ${ex.reps}   •   راحة ${ex.rest}ث'),
                  const SizedBox(height: 6),
                  Text(prev == null
                      ? 'ما عندك تسجيل سابق لهذا التمرين'
                      : 'آخر مرة (${prev.date}): ${prev.summary}'),
                  if (best != null) Text('أفضل وزن: ${fmtNum(best)} كغ'),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          Text('تسجيل اليوم', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          for (var i = 0; i < wc.length; i++)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(children: [
                SizedBox(width: 28, child: Text('${i + 1}')),
                Expanded(
                  child: TextField(
                    controller: wc[i],
                    keyboardType:
                        const TextInputType.numberWithOptions(decimal: true),
                    decoration: const InputDecoration(
                        labelText: 'الوزن (كغ)',
                        isDense: true,
                        border: OutlineInputBorder()),
                  ),
                ),
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 8),
                  child: Text('×'),
                ),
                Expanded(
                  child: TextField(
                    controller: rc[i],
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                        labelText: 'التكرارات',
                        isDense: true,
                        border: OutlineInputBorder()),
                  ),
                ),
              ]),
            ),
          Row(children: [
            TextButton.icon(
              onPressed: addSet,
              icon: const Icon(Icons.add),
              label: const Text('مجموعة'),
            ),
            const Spacer(),
            FilledButton.icon(
              onPressed: save,
              icon: const Icon(Icons.check),
              label: const Text('حفظ'),
            ),
          ]),
          const Divider(height: 32),
          Text('السجل', style: Theme.of(context).textTheme.titleMedium),
          if (history.isEmpty)
            const Padding(
              padding: EdgeInsets.only(top: 8),
              child: Text('لا يوجد سجل بعد'),
            ),
          for (final e in history)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(e.date),
              subtitle: Text(e.summary),
              trailing: IconButton(
                icon: const Icon(Icons.delete_outline),
                onPressed: () => deleteEntry(e),
              ),
            ),
        ],
      ),
    );
  }
}

// ───────────────────────── الوزن والقياسات ─────────────────────────

class BodyPage extends StatefulWidget {
  const BodyPage({super.key});

  @override
  State<BodyPage> createState() => _BodyPageState();
}

class _BodyPageState extends State<BodyPage> {
  List<BodyEntry> entries = [];
  String metric = 'weight';
  SharedPreferences? prefs;

  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    prefs = await SharedPreferences.getInstance();
    final s = prefs!.getString('body');
    if (s != null) {
      entries = (jsonDecode(s) as List)
          .map((e) => BodyEntry.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
    }
    if (mounted) setState(() {});
  }

  void save() {
    prefs?.setString('body', jsonEncode(entries.map((e) => e.toJson()).toList()));
  }

  Future<void> add() async {
    final ctl = {for (final k in bodyMetrics.keys) k: TextEditingController()};
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('قياس جديد (اليوم)'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final k in bodyMetrics.keys)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: TextField(
                    controller: ctl[k],
                    keyboardType:
                        const TextInputType.numberWithOptions(decimal: true),
                    decoration: InputDecoration(
                      labelText: bodyMetrics[k],
                      border: const OutlineInputBorder(),
                    ),
                  ),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('إلغاء')),
          FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('حفظ')),
        ],
      ),
    );
    if (ok != true) return;
    final vals = <String, double>{};
    ctl.forEach((k, c) {
      final x = double.tryParse(c.text.trim().replaceAll(',', '.'));
      if (x != null) vals[k] = x;
    });
    if (vals.isEmpty) return;
    final today = todayStr();
    setState(() {
      final i = entries.indexWhere((e) => e.date == today);
      if (i >= 0) {
        entries[i].v.addAll(vals);
      } else {
        entries.add(BodyEntry(today, vals));
      }
      entries.sort((a, b) => a.date.compareTo(b.date));
    });
    save();
  }

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.primary;
    final pts = entries
        .where((e) => e.v.containsKey(metric))
        .map((e) => e.v[metric]!)
        .toList();
    String? change;
    if (pts.length >= 2) {
      final d = pts.last - pts.first;
      change = 'التغيّر منذ أول قياس: ${d > 0 ? '+' : ''}${d.toStringAsFixed(1)}';
    }
    final history = entries.reversed.toList();

    return Scaffold(
      appBar: AppBar(title: const Text('الوزن والقياسات')),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: add,
        icon: const Icon(Icons.add),
        label: const Text('قياس'),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 90),
        children: [
          Wrap(
            spacing: 8,
            children: [
              for (final k in bodyMetrics.keys)
                ChoiceChip(
                  label: Text(bodyShort[k]!),
                  selected: metric == k,
                  onSelected: (_) => setState(() => metric = k),
                ),
            ],
          ),
          const SizedBox(height: 12),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                children: [
                  SizedBox(
                    height: 200,
                    width: double.infinity,
                    child: pts.isEmpty
                        ? const Center(child: Text('لا توجد قياسات بعد'))
                        : CustomPaint(painter: ChartPainter(pts, color)),
                  ),
                  if (change != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text('${bodyMetrics[metric]}  •  $change'),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 8),
          for (final e in history)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(e.date),
              subtitle: Text(e.v.entries
                  .map((x) => '${bodyShort[x.key]}: ${fmtNum(x.value)}')
                  .join('   ')),
              trailing: IconButton(
                icon: const Icon(Icons.delete_outline),
                onPressed: () {
                  setState(() => entries.remove(e));
                  save();
                },
              ),
            ),
        ],
      ),
    );
  }
}

class ChartPainter extends CustomPainter {
  final List<double> values;
  final Color color;
  ChartPainter(this.values, this.color);

  void label(Canvas canvas, String s, Offset o) {
    final tp = TextPainter(
      text: TextSpan(
          text: s, style: const TextStyle(fontSize: 10, color: Colors.grey)),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(canvas, o);
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (values.isEmpty) return;
    const padL = 40.0, padR = 12.0, padT = 12.0, padB = 12.0;
    final w = size.width - padL - padR;
    final h = size.height - padT - padB;
    var lo = values.reduce(min);
    var hi = values.reduce(max);
    if (hi - lo < 0.5) {
      lo -= 1;
      hi += 1;
    } else {
      final pad = (hi - lo) * 0.1;
      lo -= pad;
      hi += pad;
    }

    Offset pt(int i) => Offset(
          padL + (values.length == 1 ? w / 2 : w * i / (values.length - 1)),
          padT + h * (1 - (values[i] - lo) / (hi - lo)),
        );

    final grid = Paint()
      ..color = Colors.grey.shade400
      ..strokeWidth = 1;
    for (var k = 0; k <= 3; k++) {
      final y = padT + h * k / 3;
      canvas.drawLine(Offset(padL, y), Offset(size.width - padR, y), grid);
      label(canvas, (hi - (hi - lo) * k / 3).toStringAsFixed(1), Offset(0, y - 7));
    }

    final line = Paint()
      ..color = color
      ..strokeWidth = 3
      ..style = PaintingStyle.stroke
      ..strokeJoin = StrokeJoin.round;
    final path = Path()..moveTo(pt(0).dx, pt(0).dy);
    for (var i = 1; i < values.length; i++) {
      path.lineTo(pt(i).dx, pt(i).dy);
    }
    canvas.drawPath(path, line);

    final dot = Paint()..color = color;
    for (var i = 0; i < values.length; i++) {
      canvas.drawCircle(pt(i), 4, dot);
    }
  }

  @override
  bool shouldRepaint(covariant ChartPainter old) => true;
}

// ───────────────────────── مشغّل الفيديو ─────────────────────────

class VideoPage extends StatefulWidget {
  final String path, title;
  const VideoPage({super.key, required this.path, required this.title});

  @override
  State<VideoPage> createState() => _VideoPageState();
}

class _VideoPageState extends State<VideoPage> {
  late final VideoPlayerController c;
  bool ready = false;
  bool full = false;
  double speed = 1.0;

  @override
  void initState() {
    super.initState();
    c = VideoPlayerController.file(File(widget.path));
    c.addListener(() {
      if (mounted) setState(() {});
    });
    c.initialize().then((_) {
      if (!mounted) return;
      setState(() => ready = true);
      c.setLooping(true);
      c.play();
    });
  }

  @override
  void dispose() {
    c.dispose();
    SystemChrome.setPreferredOrientations(DeviceOrientation.values);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    super.dispose();
  }

  void toggleFull() {
    full = !full;
    if (full) {
      SystemChrome.setPreferredOrientations(
          [DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]);
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    } else {
      SystemChrome.setPreferredOrientations(DeviceOrientation.values);
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    }
    setState(() {});
  }

  Future<void> seek(int seconds) async {
    final pos = await c.position ?? Duration.zero;
    var t = pos + Duration(seconds: seconds);
    if (t < Duration.zero) t = Duration.zero;
    if (t > c.value.duration) t = c.value.duration;
    await c.seekTo(t);
  }

  String speedLabel(double s) =>
      s == s.roundToDouble() ? '${s.toInt()}x' : '${s}x';

  Widget controls() {
    final fg = full ? Colors.white : null;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        VideoProgressIndicator(
          c,
          allowScrubbing: true,
          padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 8),
        ),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            IconButton(
              color: fg,
              tooltip: 'رجوع 5 ثواني',
              icon: const Icon(Icons.replay_5),
              onPressed: () => seek(-5),
            ),
            IconButton(
              color: fg,
              iconSize: 40,
              icon: Icon(c.value.isPlaying ? Icons.pause : Icons.play_arrow),
              onPressed: () => c.value.isPlaying ? c.pause() : c.play(),
            ),
            IconButton(
              color: fg,
              tooltip: 'تقديم 5 ثواني',
              icon: const Icon(Icons.forward_5),
              onPressed: () => seek(5),
            ),
            PopupMenuButton<double>(
              tooltip: 'سرعة التشغيل',
              onSelected: (v) {
                c.setPlaybackSpeed(v);
                setState(() => speed = v);
              },
              itemBuilder: (_) => [
                for (final s in [0.25, 0.5, 0.75, 1.0, 1.5])
                  PopupMenuItem(value: s, child: Text(speedLabel(s))),
              ],
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                child: Text(
                  speedLabel(speed),
                  style: TextStyle(fontWeight: FontWeight.bold, color: fg),
                ),
              ),
            ),
            IconButton(
              color: fg,
              tooltip: full ? 'تصغير' : 'ملء الشاشة',
              icon: Icon(full ? Icons.fullscreen_exit : Icons.fullscreen),
              onPressed: toggleFull,
            ),
          ],
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    Widget body;
    if (!ready) {
      body = const Center(child: CircularProgressIndicator());
    } else if (full) {
      body = Stack(
        children: [
          Center(
            child: AspectRatio(
                aspectRatio: c.value.aspectRatio, child: VideoPlayer(c)),
          ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: Container(color: Colors.black54, child: controls()),
          ),
        ],
      );
    } else {
      body = Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          AspectRatio(aspectRatio: c.value.aspectRatio, child: VideoPlayer(c)),
          controls(),
        ],
      );
    }
    return Scaffold(
      backgroundColor: full ? Colors.black : null,
      appBar: full ? null : AppBar(title: Text(widget.title)),
      body: body,
    );
  }
}
