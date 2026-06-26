// X32 Control — Behringer X32/M32 리모트 (Flutter).
// X32는 OSC 메시지를 UDP 포트 10023으로 주고받아 제어한다.
//  - 채널 페이더: /ch/NN/mix/fader    (float 0.0~1.0, NN=01~32)
//  - 채널 뮤트  : /ch/NN/mix/on       (int 1=켜짐/소리남, 0=뮤트)
//  - 채널 팬    : /ch/NN/mix/pan      (float 0.0~1.0, 0.5=중앙)
//  - 채널 이름  : /ch/NN/config/name  (string)
//  - 채널 색상  : /ch/NN/config/color (int 0~15)
//  - 메인 페이더: /main/st/mix/fader  (float 0.0~1.0)
//  - 메인 뮤트  : /main/st/mix/on     (int 1=소리남, 0=뮤트)
//  - /xremote   : 보내면 X32가 ~10초간 변경값을 보내줌 → 주기적으로 갱신
//  - 주소만(인자 없이) 보내면 현재값을 되돌려줌(연결 시 동기화에 사용)
import 'dart:async';
import 'dart:io';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' show FontFeature;
import 'package:flutter/material.dart';

const int kPort = 10023;
const int kChannels = 32;

void main() => runApp(const X32App());

class X32App extends StatelessWidget {
  const X32App({super.key});
  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'X32 Control',
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark(useMaterial3: true).copyWith(
        scaffoldBackgroundColor: const Color(0xFF15181C),
      ),
      home: const MixerScreen(),
    );
  }
}

// ===== OSC 인코딩/디코딩 (표준 OSC 1.0) =====
List<int> _pad4(List<int> b) {
  final pad = (4 - (b.length % 4)) % 4;
  return [...b, ...List.filled(pad, 0)];
}

Uint8List oscEncode(String address, List<Object> args) {
  final out = <int>[];
  out.addAll(_pad4([...utf8.encode(address), 0]));
  final tag = StringBuffer(',');
  for (final a in args) {
    tag.write(a is int ? 'i' : (a is double ? 'f' : 's'));
  }
  out.addAll(_pad4([...utf8.encode(tag.toString()), 0]));
  for (final a in args) {
    if (a is int) {
      final bd = ByteData(4)..setInt32(0, a, Endian.big);
      out.addAll(bd.buffer.asUint8List());
    } else if (a is double) {
      final bd = ByteData(4)..setFloat32(0, a, Endian.big);
      out.addAll(bd.buffer.asUint8List());
    } else if (a is String) {
      out.addAll(_pad4([...utf8.encode(a), 0]));
    }
  }
  return Uint8List.fromList(out);
}

class OscMsg {
  final String address;
  final List<Object> args;
  OscMsg(this.address, this.args);
}

OscMsg? oscDecode(Uint8List data) {
  try {
    int i = 0;
    String readStr() {
      final start = i;
      while (i < data.length && data[i] != 0) i++;
      final s = utf8.decode(data.sublist(start, i));
      i++; // null
      i = (i + 3) & ~3; // 4바이트 정렬
      return s;
    }

    final address = readStr();
    if (i >= data.length || data[i] != 0x2c) return OscMsg(address, const []); // ',' 없음
    final tags = readStr(); // ",ifs..."
    final args = <Object>[];
    for (int t = 1; t < tags.length; t++) {
      final c = tags[t];
      if (c == 'i') {
        args.add(ByteData.sublistView(data, i, i + 4).getInt32(0, Endian.big));
        i += 4;
      } else if (c == 'f') {
        args.add(ByteData.sublistView(data, i, i + 4).getFloat32(0, Endian.big));
        i += 4;
      } else if (c == 's') {
        args.add(readStr());
      } else {
        break;
      }
    }
    return OscMsg(address, args);
  } catch (_) {
    return null;
  }
}

String _nn(int ch1based) => ch1based.toString().padLeft(2, '0');

// X32 페이더 float(0~1) → dB. 표준 4구간 pseudo-log 변환([-90,+10]dB).
//  f=0.75→0dB, f=1.0→+10dB, f=0.5→-10dB, f=0→-∞
String faderDb(double f) {
  if (f <= 0.0) return '-∞';
  double db;
  if (f >= 0.5) {
    db = f * 40.0 - 30.0;
  } else if (f >= 0.25) {
    db = f * 80.0 - 50.0;
  } else if (f >= 0.0625) {
    db = f * 160.0 - 70.0;
  } else {
    db = f * 480.0 - 90.0;
  }
  final s = db >= 0 ? '+${db.toStringAsFixed(1)}' : db.toStringAsFixed(1);
  return '$s dB';
}

// X32 채널 색상 코드(0~15) → 화면 색. 8~15는 LCD 반전 버전이라 같은 색조로 처리.
Color chColor(int c) {
  switch (c % 8) {
    case 1:
      return const Color(0xFFE53935); // Red
    case 2:
      return const Color(0xFF43A047); // Green
    case 3:
      return const Color(0xFFFDD835); // Yellow
    case 4:
      return const Color(0xFF1E88E5); // Blue
    case 5:
      return const Color(0xFFD81B60); // Magenta
    case 6:
      return const Color(0xFF00ACC1); // Cyan
    case 7:
      return const Color(0xFFECEFF1); // White
    default:
      return const Color(0xFF3A4049); // Off/grey
  }
}

// 팬 float(0~1, 0.5=중앙) → 라벨. L100 ~ C ~ R100
String panLabel(double p) {
  final v = ((p - 0.5) * 200).round();
  if (v == 0) return 'C';
  return v < 0 ? 'L${-v}' : 'R$v';
}

// ===== 믹서 화면 =====
class MixerScreen extends StatefulWidget {
  const MixerScreen({super.key});
  @override
  State<MixerScreen> createState() => _MixerScreenState();
}

class _MixerScreenState extends State<MixerScreen> {
  final _ipCtrl = TextEditingController(text: '192.168.0.64');
  RawDatagramSocket? _socket;
  InternetAddress? _dest;
  Timer? _renew;
  bool _connected = false;

  final List<double> _faders = List.filled(kChannels, 0.0);
  final List<bool> _on = List.filled(kChannels, true); // true=소리남, false=뮤트
  final List<double> _pans = List.filled(kChannels, 0.5); // 0.5=중앙
  final List<String> _names = List.filled(kChannels, ''); // 콘솔 채널 이름
  final List<int> _colors = List.filled(kChannels, 0); // 콘솔 색상 코드
  double _mainFader = 0.75;
  bool _mainOn = true;

  @override
  void dispose() {
    _disconnect();
    _ipCtrl.dispose();
    super.dispose();
  }

  Future<void> _connect() async {
    await _disconnect();
    final ip = _ipCtrl.text.trim();
    try {
      _dest = InternetAddress(ip);
      _socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
      _socket!.listen(_onEvent);
      setState(() => _connected = true);
      _queryAll();
      _send('/xremote');
      _renew = Timer.periodic(const Duration(seconds: 8), (_) => _send('/xremote'));
      _snack('연결됨: $ip');
    } catch (e) {
      _snack('연결 실패: $e');
    }
  }

  Future<void> _disconnect() async {
    _renew?.cancel();
    _renew = null;
    _socket?.close();
    _socket = null;
    if (mounted) setState(() => _connected = false);
  }

  void _send(String addr, [List<Object> args = const []]) {
    final s = _socket, d = _dest;
    if (s == null || d == null) return;
    try {
      s.send(oscEncode(addr, args), d, kPort);
    } catch (_) {}
  }

  void _queryAll() {
    for (int c = 1; c <= kChannels; c++) {
      final nn = _nn(c);
      _send('/ch/$nn/mix/fader');
      _send('/ch/$nn/mix/on');
      _send('/ch/$nn/mix/pan');
      _send('/ch/$nn/config/name');
      _send('/ch/$nn/config/color');
    }
    _send('/main/st/mix/fader');
    _send('/main/st/mix/on');
  }

  void _onEvent(RawSocketEvent e) {
    if (e != RawSocketEvent.read) return;
    final dg = _socket?.receive();
    if (dg == null) return;
    final m = oscDecode(dg.data);
    if (m == null || m.args.isEmpty) return;

    // 채널 mix: fader / on / pan
    final mix = RegExp(r'^/ch/(\d\d)/mix/(fader|on|pan)$').firstMatch(m.address);
    if (mix != null) {
      final idx = int.parse(mix.group(1)!) - 1;
      if (idx < 0 || idx >= kChannels) return;
      final a = m.args.first;
      setState(() {
        switch (mix.group(2)) {
          case 'fader':
            if (a is double) _faders[idx] = a.clamp(0.0, 1.0);
            break;
          case 'pan':
            if (a is double) _pans[idx] = a.clamp(0.0, 1.0);
            break;
          case 'on':
            _on[idx] = (a is int ? a : (a is double ? a.round() : 1)) != 0;
            break;
        }
      });
      return;
    }

    // 채널 config: name / color
    final cfg = RegExp(r'^/ch/(\d\d)/config/(name|color)$').firstMatch(m.address);
    if (cfg != null) {
      final idx = int.parse(cfg.group(1)!) - 1;
      if (idx < 0 || idx >= kChannels) return;
      final a = m.args.first;
      setState(() {
        if (cfg.group(2) == 'name' && a is String) {
          _names[idx] = a.trim();
        } else if (cfg.group(2) == 'color') {
          _colors[idx] = a is int ? a : (a is double ? a.round() : 0);
        }
      });
      return;
    }

    // 메인 스트립
    if (m.address == '/main/st/mix/fader' && m.args.first is double) {
      setState(() => _mainFader = (m.args.first as double).clamp(0.0, 1.0));
    } else if (m.address == '/main/st/mix/on') {
      final a = m.args.first;
      setState(() => _mainOn = (a is int ? a : (a is double ? a.round() : 1)) != 0);
    }
  }

  void _setFader(int idx, double v) {
    setState(() => _faders[idx] = v);
    _send('/ch/${_nn(idx + 1)}/mix/fader', [v]);
  }

  void _setPan(int idx, double v) {
    setState(() => _pans[idx] = v);
    _send('/ch/${_nn(idx + 1)}/mix/pan', [v]);
  }

  void _toggleMute(int idx) {
    final newOn = !_on[idx];
    setState(() => _on[idx] = newOn);
    _send('/ch/${_nn(idx + 1)}/mix/on', [newOn ? 1 : 0]);
  }

  void _setMain(double v) {
    setState(() => _mainFader = v);
    _send('/main/st/mix/fader', [v]);
  }

  void _toggleMainMute() {
    final newOn = !_mainOn;
    setState(() => _mainOn = newOn);
    _send('/main/st/mix/on', [newOn ? 1 : 0]);
  }

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(msg), duration: const Duration(seconds: 2)),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            _topBar(),
            Expanded(
              child: Row(
                children: [
                  Expanded(
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      child: Row(
                        children: [
                          for (int i = 0; i < kChannels; i++) _channelStrip(i),
                        ],
                      ),
                    ),
                  ),
                  Container(width: 1, color: const Color(0xFF2A2F36)),
                  _mainStrip(),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _topBar() {
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      color: const Color(0xFF1C2127),
      child: Row(
        children: [
          const Text('🎛️ X32', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18)),
          const SizedBox(width: 16),
          SizedBox(
            width: 180,
            child: TextField(
              controller: _ipCtrl,
              keyboardType: TextInputType.text,
              decoration: const InputDecoration(
                isDense: true,
                labelText: '콘솔 IP',
                hintText: '192.168.0.64',
                border: OutlineInputBorder(),
              ),
            ),
          ),
          const SizedBox(width: 12),
          FilledButton(
            onPressed: _connected ? _disconnect : _connect,
            child: Text(_connected ? '연결 끊기' : '연결'),
          ),
          const SizedBox(width: 12),
          Icon(Icons.circle, size: 12, color: _connected ? Colors.green : Colors.grey),
          const SizedBox(width: 4),
          Text(_connected ? '연결됨' : '끊김', style: const TextStyle(color: Colors.grey)),
        ],
      ),
    );
  }

  // 세로 페이더 — 부모가 준 높이에 정확히 맞춰 길이 자동 조절(작은 화면도 안 깨짐).
  Widget _verticalFader(double value, ValueChanged<double> onChanged) {
    return LayoutBuilder(
      builder: (ctx, c) {
        final h = c.maxHeight.isFinite && c.maxHeight > 60 ? c.maxHeight : 160.0;
        return RotatedBox(
          quarterTurns: 3,
          child: SizedBox(width: h, child: Slider(value: value, onChanged: onChanged)),
        );
      },
    );
  }

  // 작은 가로 팬 슬라이더
  Widget _panSlider(int idx) {
    return SliderTheme(
      data: SliderTheme.of(context).copyWith(
        trackHeight: 2,
        thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
        overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
        activeTrackColor: const Color(0xFF5C6BC0),
        inactiveTrackColor: const Color(0xFF2A2F36),
      ),
      child: Slider(
        value: _pans[idx],
        onChanged: (v) => _setPan(idx, v),
      ),
    );
  }

  Widget _channelStrip(int idx) {
    final on = _on[idx];
    final name = _names[idx].isEmpty ? 'CH ${_nn(idx + 1)}' : _names[idx];
    return Container(
      width: 72,
      margin: const EdgeInsets.symmetric(horizontal: 2),
      decoration: BoxDecoration(
        color: const Color(0xFF1A1F25),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        children: [
          // 색상 띠 (콘솔 채널 색)
          Container(
            height: 5,
            margin: const EdgeInsets.fromLTRB(6, 6, 6, 0),
            decoration: BoxDecoration(
              color: chColor(_colors[idx]),
              borderRadius: BorderRadius.circular(3),
            ),
          ),
          const SizedBox(height: 3),
          // 채널 이름 (없으면 CH NN)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 2),
            child: Text(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 11, color: Colors.white, fontWeight: FontWeight.w600),
            ),
          ),
          // 세로 페이더
          Expanded(child: Center(child: _verticalFader(_faders[idx], (v) => _setFader(idx, v)))),
          // dB 표시 (실시간)
          Text(
            faderDb(_faders[idx]),
            style: const TextStyle(fontSize: 10, color: Color(0xFF9AA4B0), fontFeatures: [FontFeature('tnum')]),
          ),
          // 팬
          SizedBox(height: 22, child: _panSlider(idx)),
          Text(
            panLabel(_pans[idx]),
            style: const TextStyle(fontSize: 9, color: Color(0xFF8A94A0)),
          ),
          // 뮤트 버튼
          Padding(
            padding: const EdgeInsets.only(bottom: 8, top: 2, left: 6, right: 6),
            child: SizedBox(
              width: double.infinity,
              child: FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: on ? const Color(0xFF2A2F36) : const Color(0xFFD13A30),
                  padding: const EdgeInsets.symmetric(vertical: 8),
                ),
                onPressed: () => _toggleMute(idx),
                child: Text(on ? 'ON' : 'MUTE', style: const TextStyle(fontSize: 11)),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _mainStrip() {
    return Container(
      width: 86,
      color: const Color(0xFF20262D),
      child: Column(
        children: [
          const SizedBox(height: 8),
          const Text('MAIN', style: TextStyle(fontWeight: FontWeight.bold, color: Colors.amber)),
          const SizedBox(height: 2),
          Expanded(child: Center(child: _verticalFader(_mainFader, _setMain))),
          Text(
            faderDb(_mainFader),
            style: const TextStyle(fontSize: 10, color: Color(0xFF9AA4B0), fontFeatures: [FontFeature('tnum')]),
          ),
          const SizedBox(height: 6),
          Padding(
            padding: const EdgeInsets.only(bottom: 12, left: 8, right: 8),
            child: SizedBox(
              width: double.infinity,
              child: FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: _mainOn ? const Color(0xFF2A2F36) : const Color(0xFFD13A30),
                  padding: const EdgeInsets.symmetric(vertical: 8),
                ),
                onPressed: _toggleMainMute,
                child: Text(_mainOn ? 'ON' : 'MUTE', style: const TextStyle(fontSize: 11)),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
