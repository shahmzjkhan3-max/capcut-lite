import 'dart:convert';
import 'dart:io';
import 'dart:math' show max;

import 'package:ffmpeg_kit_flutter_new/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_new/ffprobe_kit.dart';
import 'package:ffmpeg_kit_flutter_new/return_code.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:gal/gal.dart';
import 'package:http/http.dart' as http;
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:video_player/video_player.dart';

void main() => runApp(const App());

// ---------- Filters (FFmpeg expressions). Har filter kisi bhi waqt par lag sakta hai ----------
const Map<String, String> kFilters = {
  'Black & White': 'hue=s=0',
  'Sepia':
      'colorchannelmixer=.393:.769:.189:0:.349:.686:.168:0:.272:.534:.131',
  'Warm': 'colorbalance=rs=.25:rm=.2:bs=-.25:bm=-.2',
  'Cool': 'colorbalance=rs=-.25:rm=-.2:bs=.25:bm=.2',
  'Bright': 'eq=brightness=0.15',
  'Dark': 'eq=brightness=-0.15',
  'High Contrast': 'eq=contrast=1.5',
  'Vivid': 'eq=saturation=1.8',
  'Faded': 'eq=saturation=0.6:contrast=0.9:brightness=0.05',
  'Vintage': 'curves=preset=vintage',
  'Cinematic': 'curves=preset=strong_contrast',
  'Cross Process': 'curves=preset=cross_process',
  'Negative': 'negate',
  'Blur': 'gblur=sigma=8',
  'Sharpen': 'unsharp=5:5:1.5',
  'Film Grain': 'noise=alls=20:allf=t',
  'Mirror': 'hflip',
  'Upside Down': 'vflip',
  'Sketch': 'edgedetect=low=0.1:high=0.3',
  'Hue Shift': 'hue=h=90',
  'Rainbow': 'hue=H=2*PI*t/3',
  'Pulse': "eq=brightness='0.12*sin(2*PI*t*3)':eval=frame",
};

const Map<String, String> kTextY = {
  'top': 'h*0.08',
  'center': '(h-text_h)/2',
  'bottom': 'h*0.80',
};

const List<String> kColors = ['white', 'yellow', 'red', 'cyan', 'lime', 'black'];

// ---------- Models ----------
class Clip {
  Clip(this.path, this.dur) : end = dur;
  final String path;
  final double dur;
  double start = 0;
  double end;
  double speed = 1;
  double get length => (end - start) / speed;
}

class TextItem {
  TextItem(this.text, this.start, this.end, this.pos, this.color, this.size);
  final String text, pos, color;
  final double start, end, size;
}

class FilterItem {
  FilterItem(this.name, this.start, this.end);
  final String name;
  final double start, end;
}

class App extends StatelessWidget {
  const App({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'CapCut Lite',
        theme: ThemeData.dark(useMaterial3: true),
        home: const EditorPage(),
      );
}

class EditorPage extends StatefulWidget {
  const EditorPage({super.key});
  @override
  State<EditorPage> createState() => _EditorPageState();
}

class _EditorPageState extends State<EditorPage> {
  final List<Clip> _clips = [];
  final List<TextItem> _texts = [];
  final List<FilterItem> _filters = [];
  VideoPlayerController? _c;
  int _sel = -1;
  String? _music;
  double _musicVol = 0.6;
  bool _busy = false;
  String _status = '';

  RangeValues _tr = const RangeValues(0, 1e9);
  RangeValues _fr = const RangeValues(0, 1e9);
  String _fname = kFilters.keys.first;
  String _tpos = 'bottom', _tcolor = 'white';
  double _tsize = 48;
  final _textCtl = TextEditingController();

  final _prompt = TextEditingController();
  final _endpoint = TextEditingController();
  final _key = TextEditingController();

  double get _total => _clips.fold(0.0, (a, c) => a + c.length);

  @override
  void dispose() {
    _c?.dispose();
    super.dispose();
  }

  void _msg(String s) {
    if (mounted) setState(() => _status = s);
  }

  RangeValues _fit(RangeValues r) {
    final t = _total;
    final s = r.start.clamp(0.0, t).toDouble();
    var e = r.end.clamp(0.0, t).toDouble();
    if (e < s) e = s;
    return RangeValues(s, e);
  }

  // ---------- Clips ----------
  Future<void> _addClip(String path) async {
    final t = VideoPlayerController.file(File(path));
    await t.initialize();
    final d = max(t.value.duration.inMilliseconds / 1000.0, 0.1);
    await t.dispose();
    setState(() => _clips.add(Clip(path, d)));
    await _select(_clips.length - 1);
  }

  Future<void> _pickClip() async {
    try {
      final x = await ImagePicker().pickVideo(source: ImageSource.gallery);
      if (x == null) return;
      _msg('Video load ho rahi hai...');
      await _addClip(x.path);
      _msg('');
    } catch (e) {
      _msg('Video error: $e');
    }
  }

  Future<void> _select(int i) async {
    final old = _c;
    setState(() => _c = null);
    await old?.dispose();
    final c = VideoPlayerController.file(File(_clips[i].path));
    await c.initialize();
    if (!mounted) return;
    setState(() {
      _c = c;
      _sel = i;
    });
    await c.seekTo(Duration(milliseconds: (_clips[i].start * 1000).round()));
    c.play();
  }

  Future<void> _deleteSel() async {
    if (_sel < 0) return;
    _clips.removeAt(_sel);
    final old = _c;
    setState(() {
      _c = null;
      _sel = -1;
    });
    await old?.dispose();
    if (_clips.isNotEmpty) await _select(0);
  }

  void _reorder(int o, int n) {
    final cur = (_sel >= 0 && _sel < _clips.length) ? _clips[_sel] : null;
    if (n > o) n--;
    setState(() {
      _clips.insert(n, _clips.removeAt(o));
      _sel = cur == null ? -1 : _clips.indexOf(cur);
    });
  }

  // ---------- Text / Filter add ----------
  void _addText() {
    final v = _fit(_tr);
    if (_textCtl.text.trim().isEmpty || v.end - v.start < 0.1) {
      _msg('Text likhein aur waqt chunein');
      return;
    }
    setState(() {
      _texts.add(TextItem(
          _textCtl.text.trim(), v.start, v.end, _tpos, _tcolor, _tsize));
      _textCtl.clear();
      _status = '';
    });
  }

  void _addFilter() {
    final v = _fit(_fr);
    if (v.end - v.start < 0.1) {
      _msg('Filter ke liye waqt chunein');
      return;
    }
    setState(() {
      _filters.add(FilterItem(_fname, v.start, v.end));
      _status = '';
    });
  }

  Future<void> _pickMusic() async {
    try {
      final r = await FilePicker.platform.pickFiles(type: FileType.audio);
      final p = r?.files.single.path;
      if (p != null) setState(() => _music = p);
    } catch (e) {
      _msg('Music error: $e');
    }
  }

  // ---------- Rendering ----------
  Future<bool> _run(String cmd) async {
    final s = await FFmpegKit.execute(cmd);
    if (ReturnCode.isSuccess(await s.getReturnCode())) return true;
    final log = (await s.getOutput()) ?? '';
    _msg('Fail: ${log.substring(max(0, log.length - 250))}');
    return false;
  }

  Future<bool> _hasAudio(String p) async {
    final s = await FFprobeKit.getMediaInformation(p);
    final info = s.getMediaInformation();
    return info?.getStreams().any((x) => x.getType() == 'audio') ?? false;
  }

  Future<String> _font() async {
    for (final f in [
      '/system/fonts/Roboto-Regular.ttf',
      '/system/fonts/DroidSans.ttf',
      '/system/fonts/NotoSans-Regular.ttf'
    ]) {
      if (await File(f).exists()) return f;
    }
    return '/system/fonts/Roboto-Regular.ttf';
  }

  String _timed(String e, double a, double b) {
    final en =
        "enable='between(t,${a.toStringAsFixed(2)},${b.toStringAsFixed(2)})'";
    return e.contains('=') ? '$e:$en' : '$e=$en';
  }

  Future<String?> _render({required bool preview}) async {
    if (_clips.isEmpty) {
      _msg('Pehle koi video shamil karein');
      return null;
    }
    final w = preview ? 360 : 720, h = preview ? 640 : 1280;
    final dir = (await getTemporaryDirectory()).path;
    final id = DateTime.now().millisecondsSinceEpoch;

    // 1) Har clip ko ek jaisa format dein (trim + speed + size)
    final parts = <String>[];
    for (var i = 0; i < _clips.length; i++) {
      _msg('Clip ${i + 1}/${_clips.length} tayyar ho rahi hai...');
      final c = _clips[i];
      final out = '$dir/p${id}_$i.mp4';
      final vf = 'setpts=PTS/${c.speed},'
          'scale=$w:$h:force_original_aspect_ratio=decrease,'
          'pad=$w:$h:(ow-iw)/2:(oh-ih)/2,setsar=1,fps=30';
      final head = '-y -ss ${c.start.toStringAsFixed(2)} '
          '-t ${(c.end - c.start).toStringAsFixed(2)} -i "${c.path}"';
      final cmd = await _hasAudio(c.path)
          ? '$head -vf "$vf" -af "atempo=${c.speed},aresample=44100" -ac 2 '
              '-c:v libx264 -preset ultrafast -c:a aac "$out"'
          : '$head -f lavfi -i anullsrc=r=44100:cl=stereo -map 0:v -map 1:a '
              '-vf "$vf" -shortest -c:v libx264 -preset ultrafast -c:a aac "$out"';
      if (!await _run(cmd)) return null;
      parts.add(out);
    }

    // 2) Clips ko jodein
    _msg('Clips jore ja rahe hain...');
    final list = File('$dir/list$id.txt');
    await list.writeAsString(parts.map((p) => "file '$p'").join('\n'));
    final joined = '$dir/j$id.mp4';
    if (!await _run('-y -f concat -safe 0 -i "${list.path}" -c copy "$joined"')) {
      return null;
    }

    // 3) Filters + text + music
    _msg('Filters aur text lag rahe hain...');
    final chain = <String>[];
    for (final f in _filters) {
      chain.add(_timed(kFilters[f.name]!, f.start, f.end));
    }
    final font = await _font();
    for (var i = 0; i < _texts.length; i++) {
      final t = _texts[i];
      final tf = File('$dir/t${id}_$i.txt');
      await tf.writeAsString(t.text);
      final fs = (t.size * w / 720).round();
      chain.add("drawtext=textfile='${tf.path}':fontfile='$font':"
          'fontsize=$fs:fontcolor=${t.color}:borderw=3:bordercolor=black:'
          'x=(w-text_w)/2:y=${kTextY[t.pos]}:'
          "enable='between(t,${t.start.toStringAsFixed(2)},${t.end.toStringAsFixed(2)})'");
    }
    final v = chain.isEmpty ? 'null' : chain.join(',');
    final out = '$dir/final$id.mp4';
    final cmd = _music != null
        ? '-y -i "$joined" -stream_loop -1 -i "$_music" -filter_complex '
            '"[0:v]$v[v];[1:a]volume=${_musicVol.toStringAsFixed(2)}[m];'
            '[0:a][m]amix=inputs=2:duration=first:normalize=0[a]" '
            '-map "[v]" -map "[a]" -c:v libx264 -preset ultrafast -c:a aac "$out"'
        : '-y -i "$joined" -vf "$v" -c:v libx264 -preset ultrafast -c:a copy "$out"';
    if (!await _run(cmd)) return null;
    return out;
  }

  Future<void> _preview() async {
    setState(() => _busy = true);
    final out = await _render(preview: true);
    setState(() => _busy = false);
    if (out != null && mounted) {
      _msg('');
      await showDialog(
          context: context, builder: (_) => PreviewDialog(path: out));
    }
  }

  Future<void> _export() async {
    setState(() => _busy = true);
    final out = await _render(preview: false);
    if (out != null) {
      try {
        if (!await Gal.hasAccess()) await Gal.requestAccess();
        await Gal.putVideo(out);
        _msg('Gallery mein save ho gaya');
      } catch (e) {
        _msg('Save error: $e');
      }
    }
    setState(() => _busy = false);
  }

  // ---------- AI video ----------
  Future<void> _generateAi() async {
    if (_prompt.text.trim().isEmpty || _endpoint.text.trim().isEmpty) {
      _msg('Prompt aur endpoint zaroori hain');
      return;
    }
    setState(() => _busy = true);
    _msg('AI video ban rahi hai...');
    try {
      // Generic format: POST {"prompt": "..."} -> {"video_url": "..."}
      // Apne provider ke hisaab se is hisse ko badlein.
      final res = await http.post(
        Uri.parse(_endpoint.text.trim()),
        headers: {
          'Content-Type': 'application/json',
          if (_key.text.isNotEmpty) 'Authorization': 'Bearer ${_key.text}',
        },
        body: jsonEncode({'prompt': _prompt.text.trim()}),
      );
      final url = jsonDecode(res.body)['video_url'] as String;
      final bytes = (await http.get(Uri.parse(url))).bodyBytes;
      final dir = await getTemporaryDirectory();
      final f =
          File('${dir.path}/ai_${DateTime.now().millisecondsSinceEpoch}.mp4');
      await f.writeAsBytes(bytes);
      await _addClip(f.path);
      _msg('AI video timeline mein shamil ho gayi');
    } catch (e) {
      _msg('AI error: $e');
    }
    setState(() => _busy = false);
  }

  // ---------- UI ----------
  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 5,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('CapCut Lite'),
          bottom: const TabBar(isScrollable: true, tabs: [
            Tab(icon: Icon(Icons.movie), text: 'Clips'),
            Tab(icon: Icon(Icons.title), text: 'Text'),
            Tab(icon: Icon(Icons.filter_vintage), text: 'Filters'),
            Tab(icon: Icon(Icons.music_note), text: 'Music'),
            Tab(icon: Icon(Icons.auto_awesome), text: 'AI Video'),
          ]),
        ),
        body: TabBarView(children: [
          _clipsTab(),
          _textTab(),
          _filtersTab(),
          _musicTab(),
          _aiTab(),
        ]),
        bottomNavigationBar: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(8),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              if (_status.isNotEmpty)
                Text(_status,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center),
              if (_busy) const LinearProgressIndicator(),
              Row(children: [
                Expanded(
                    child: OutlinedButton.icon(
                        onPressed: _busy ? null : _preview,
                        icon: const Icon(Icons.play_circle),
                        label: const Text('Preview'))),
                const SizedBox(width: 8),
                Expanded(
                    child: FilledButton.icon(
                        onPressed: _busy ? null : _export,
                        icon: const Icon(Icons.download),
                        label: const Text('Export MP4'))),
              ]),
            ]),
          ),
        ),
      ),
    );
  }

  Widget _range(RangeValues r, ValueChanged<RangeValues> onChanged) {
    final t = _total;
    if (t <= 0) return const Text('Pehle Clips tab mein video shamil karein');
    final v = _fit(r);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('Waqt: ${v.start.toStringAsFixed(1)}s se '
          '${v.end.toStringAsFixed(1)}s (kul ${t.toStringAsFixed(1)}s)'),
      RangeSlider(values: v, min: 0, max: t, onChanged: onChanged),
    ]);
  }

  Widget _clipsTab() {
    final c = _c;
    final sel = (_sel >= 0 && _sel < _clips.length) ? _clips[_sel] : null;
    return ListView(padding: const EdgeInsets.all(12), children: [
      if (c != null)
        Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 260),
            child: AspectRatio(
              aspectRatio: c.value.aspectRatio,
              child: GestureDetector(
                onTap: () =>
                    setState(() => c.value.isPlaying ? c.pause() : c.play()),
                child: VideoPlayer(c),
              ),
            ),
          ),
        ),
      const SizedBox(height: 8),
      FilledButton.icon(
          onPressed: _busy ? null : _pickClip,
          icon: const Icon(Icons.add),
          label: const Text('Video shamil karein')),
      if (sel != null) ...[
        const SizedBox(height: 12),
        Text('Trim: ${sel.start.toStringAsFixed(1)}s - '
            '${sel.end.toStringAsFixed(1)}s'),
        RangeSlider(
          values: RangeValues(sel.start, sel.end),
          min: 0,
          max: sel.dur,
          onChanged: (v) {
            setState(() {
              sel.start = v.start;
              sel.end = v.end;
            });
            c?.seekTo(Duration(milliseconds: (v.start * 1000).round()));
          },
        ),
        SegmentedButton<double>(
          segments: const [
            ButtonSegment(value: 0.5, label: Text('0.5x')),
            ButtonSegment(value: 1.0, label: Text('1x')),
            ButtonSegment(value: 1.5, label: Text('1.5x')),
            ButtonSegment(value: 2.0, label: Text('2x')),
          ],
          selected: {sel.speed},
          onSelectionChanged: (s) => setState(() => sel.speed = s.first),
        ),
        TextButton.icon(
            onPressed: _deleteSel,
            icon: const Icon(Icons.delete),
            label: const Text('Ye clip hatayein')),
      ],
      const Divider(),
      Text('Timeline (kul ${_total.toStringAsFixed(1)}s) - tarteeb badalne '
          'ke liye clip ko dabaye rakhein aur ghaseetein'),
      ReorderableListView(
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        onReorder: _reorder,
        children: [
          for (var i = 0; i < _clips.length; i++)
            ListTile(
              key: ObjectKey(_clips[i]),
              selected: i == _sel,
              leading: CircleAvatar(child: Text('${i + 1}')),
              title: Text('${_clips[i].length.toStringAsFixed(1)}s  '
                  '(${_clips[i].speed}x)'),
              onTap: () => _select(i),
            ),
        ],
      ),
    ]);
  }

  Widget _textTab() {
    return ListView(padding: const EdgeInsets.all(12), children: [
      TextField(
          controller: _textCtl,
          decoration: const InputDecoration(
              labelText: 'Text likhein', border: OutlineInputBorder())),
      const SizedBox(height: 8),
      Row(children: [
        Expanded(
          child: DropdownButton<String>(
            isExpanded: true,
            value: _tpos,
            items: kTextY.keys
                .map((k) => DropdownMenuItem(value: k, child: Text(k)))
                .toList(),
            onChanged: (v) => setState(() => _tpos = v!),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: DropdownButton<String>(
            isExpanded: true,
            value: _tcolor,
            items: kColors
                .map((k) => DropdownMenuItem(value: k, child: Text(k)))
                .toList(),
            onChanged: (v) => setState(() => _tcolor = v!),
          ),
        ),
      ]),
      Text('Size: ${_tsize.round()}'),
      Slider(
          value: _tsize,
          min: 24,
          max: 120,
          onChanged: (v) => setState(() => _tsize = v)),
      _range(_tr, (v) => setState(() => _tr = v)),
      FilledButton.icon(
          onPressed: _addText,
          icon: const Icon(Icons.add),
          label: const Text('Text lagayein')),
      const Divider(),
      for (var i = 0; i < _texts.length; i++)
        ListTile(
          title: Text(_texts[i].text),
          subtitle: Text('${_texts[i].start.toStringAsFixed(1)}s - '
              '${_texts[i].end.toStringAsFixed(1)}s'),
          trailing: IconButton(
              icon: const Icon(Icons.delete),
              onPressed: () => setState(() => _texts.removeAt(i))),
        ),
    ]);
  }

  Widget _filtersTab() {
    return ListView(padding: const EdgeInsets.all(12), children: [
      Wrap(spacing: 8, children: [
        for (final k in kFilters.keys)
          ChoiceChip(
              label: Text(k),
              selected: _fname == k,
              onSelected: (_) => setState(() => _fname = k)),
      ]),
      const SizedBox(height: 12),
      _range(_fr, (v) => setState(() => _fr = v)),
      FilledButton.icon(
          onPressed: _addFilter,
          icon: const Icon(Icons.add),
          label: const Text('Filter lagayein')),
      const Divider(),
      for (var i = 0; i < _filters.length; i++)
        ListTile(
          title: Text(_filters[i].name),
          subtitle: Text('${_filters[i].start.toStringAsFixed(1)}s - '
              '${_filters[i].end.toStringAsFixed(1)}s'),
          trailing: IconButton(
              icon: const Icon(Icons.delete),
              onPressed: () => setState(() => _filters.removeAt(i))),
        ),
    ]);
  }

  Widget _musicTab() {
    return ListView(padding: const EdgeInsets.all(12), children: [
      FilledButton.icon(
          onPressed: _pickMusic,
          icon: const Icon(Icons.library_music),
          label: const Text('Music chunein')),
      if (_music != null) ...[
        ListTile(
          leading: const Icon(Icons.music_note),
          title: Text(_music!.split('/').last),
          trailing: IconButton(
              icon: const Icon(Icons.delete),
              onPressed: () => setState(() => _music = null)),
        ),
        Text('Music volume: ${(_musicVol * 100).round()}%'),
        Slider(
            value: _musicVol,
            onChanged: (v) => setState(() => _musicVol = v)),
        const Text('Music video ki lambai tak chalega aur dohrayega.'),
      ],
    ]);
  }

  Widget _aiTab() {
    return ListView(padding: const EdgeInsets.all(12), children: [
      TextField(
          controller: _prompt,
          maxLines: 3,
          decoration: const InputDecoration(
              labelText: 'Video ka description',
              border: OutlineInputBorder())),
      const SizedBox(height: 12),
      TextField(
          controller: _endpoint,
          decoration: const InputDecoration(
              labelText: 'AI API endpoint (URL)',
              border: OutlineInputBorder())),
      const SizedBox(height: 12),
      TextField(
          controller: _key,
          obscureText: true,
          decoration: const InputDecoration(
              labelText: 'API key', border: OutlineInputBorder())),
      const SizedBox(height: 12),
      FilledButton.icon(
          onPressed: _busy ? null : _generateAi,
          icon: const Icon(Icons.auto_awesome),
          label: const Text('AI se video banayein')),
    ]);
  }
}

class PreviewDialog extends StatefulWidget {
  const PreviewDialog({super.key, required this.path});
  final String path;
  @override
  State<PreviewDialog> createState() => _PreviewDialogState();
}

class _PreviewDialogState extends State<PreviewDialog> {
  late final VideoPlayerController c;

  @override
  void initState() {
    super.initState();
    c = VideoPlayerController.file(File(widget.path))
      ..initialize().then((_) {
        if (mounted) setState(() {});
        c.play();
      });
  }

  @override
  void dispose() {
    c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        content: c.value.isInitialized
            ? AspectRatio(aspectRatio: c.value.aspectRatio, child: VideoPlayer(c))
            : const SizedBox(
                height: 80, child: Center(child: CircularProgressIndicator())),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Band karein'))
        ],
      );
}
