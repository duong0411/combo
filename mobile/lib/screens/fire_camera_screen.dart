import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/alerts/combo_alert.dart';
import '../core/theme/app_theme.dart';
import '../fire_ncnn/camera_rgba.dart';
import '../fire_ncnn/fire_ncnn_ffi.dart';
import '../fire_ncnn/jpeg_to_rgba.dart';
import '../services/mqtt_service.dart';

enum _VideoSource { phoneCamera, rtsp }

class FireCameraScreen extends StatefulWidget {
  const FireCameraScreen({super.key, this.active = true});

  final bool active;

  @override
  State<FireCameraScreen> createState() => _FireCameraScreenState();
}

class _FireCameraScreenState extends State<FireCameraScreen>
    with WidgetsBindingObserver {
  static const _minInferGap = Duration(milliseconds: 220);
  static const _rtspInferGap = Duration(milliseconds: 350);
  static const _autoClearDelay = Duration(seconds: 8);
  static const _prefSource = 'combo_video_source';
  static const _prefRtspUrl = 'combo_rtsp_url';
  static const _prefRtspTcp = 'combo_rtsp_tcp';
  static const _prefFireAlarm = 'combo_fire_alarm_conf';

  _VideoSource _source = _VideoSource.phoneCamera;

  // Phone camera
  List<CameraDescription> _cameras = const [];
  CameraController? _cam;
  int _camIndex = 0;
  int _camEpoch = 0;
  bool _initializingCam = false;
  bool _streamingCam = false;
  bool _torchOn = false;
  String? _camError;

  // RTSP
  final _rtspUrlCtrl = TextEditingController();
  Player? _rtspPlayer;
  VideoController? _rtspCtrl;
  StreamSubscription<bool>? _rtspPlaySub;
  StreamSubscription<bool>? _rtspBufSub;
  StreamSubscription<String>? _rtspErrSub;
  StreamSubscription<int?>? _rtspWSub;
  StreamSubscription<int?>? _rtspHSub;
  Timer? _rtspTimer;
  bool _rtspTcp = true;
  bool _rtspConnecting = false;
  bool _rtspPlaying = false;
  bool _rtspBuffering = false;
  bool _rtspUserStarted = false;
  int _rtspVideoW = 0;
  int _rtspVideoH = 0;
  String? _rtspError;

  // NCNN AI + Fire Alarm state
  List<FireDetection> _dets = const [];
  String? _aiError;
  bool _aiReady = false;
  bool _processing = false;
  bool _detectOn = true;
  bool _autoTriggerGateway = true;
  bool _triggerOnSmoke = false;
  bool _autoClearAfterCooldown = true;
  double _conf = 0.35;
  double _fireAlarm = 0.50;

  int _fireStreak = 0;
  bool _alarmLatched = false;
  DateTime? _lastFireSeenAt;
  DateTime? _lastMobileFeedbackAt;
  Timer? _cooldownTimer;

  Uint8List? _frozenJpeg;
  int _frameW = 0;
  int _frameH = 0;
  int _framesProcessed = 0;
  int _lastInferMs = 0;
  DateTime? _lastInferAt;
  DateTime _lastStreamSample = DateTime.fromMillisecondsSinceEpoch(0);

  // 0 = fire (đỏ cam rực), 1 = smoke (vàng xám)
  static const _palette = <Color>[
    Color(0xFFFF3B30),
    Color(0xFFF59E0B),
  ];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _bootstrap();
  }

  Future<void> _bootstrap() async {
    await Future.wait([
      _bootstrapAi(),
      _loadPrefs(),
    ]);
    if (!mounted || !widget.active) return;
    if (_source == _VideoSource.phoneCamera) {
      await _initCamera();
    } else if (_rtspUrlCtrl.text.trim().isNotEmpty && _rtspUserStarted) {
      await _connectRtsp();
    }
  }

  Future<void> _loadPrefs() async {
    final prefs = await SharedPreferences.getInstance();
    final savedSrc = prefs.getString(_prefSource);
    final savedUrl = prefs.getString(_prefRtspUrl) ?? '';
    final savedTcp = prefs.getBool(_prefRtspTcp) ?? true;
    final savedAlarm = prefs.getDouble(_prefFireAlarm);
    if (!mounted) return;
    setState(() {
      _source = savedSrc == 'rtsp'
          ? _VideoSource.rtsp
          : _VideoSource.phoneCamera;
      _rtspUrlCtrl.text = savedUrl;
      _rtspTcp = savedTcp;
      if (savedAlarm != null) {
        _fireAlarm = savedAlarm.clamp(0.30, 0.90).toDouble();
      }
    });
  }

  Future<void> _savePrefs() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _prefSource,
      _source == _VideoSource.rtsp ? 'rtsp' : 'phone',
    );
    await prefs.setString(_prefRtspUrl, _rtspUrlCtrl.text.trim());
    await prefs.setBool(_prefRtspTcp, _rtspTcp);
    await prefs.setDouble(_prefFireAlarm, _fireAlarm);
  }

  @override
  void didUpdateWidget(covariant FireCameraScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active == oldWidget.active) return;
    if (widget.active) {
      if (_source == _VideoSource.phoneCamera && _frozenJpeg == null) {
        _initCamera();
      } else if (_source == _VideoSource.rtsp &&
          _rtspUserStarted &&
          _frozenJpeg == null &&
          _rtspUrlCtrl.text.trim().isNotEmpty) {
        _connectRtsp();
      }
    } else {
      _disposeCamera();
      _stopRtsp(keepUserIntent: true);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused) {
      _disposeCamera();
      _stopRtsp(keepUserIntent: true);
    } else if (state == AppLifecycleState.resumed &&
        widget.active &&
        _frozenJpeg == null) {
      if (_source == _VideoSource.phoneCamera) {
        _initCamera();
      } else if (_source == _VideoSource.rtsp &&
          _rtspUserStarted &&
          _rtspUrlCtrl.text.trim().isNotEmpty) {
        _connectRtsp();
      }
    }
  }

  Future<void> _bootstrapAi() async {
    try {
      await FireNcnn.instance.ensureLoaded();
      if (mounted) {
        setState(() {
          _aiReady = true;
          _aiError = null;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _aiError = e.toString());
    }
  }

  Future<void> _switchSource(_VideoSource next) async {
    if (_source == next) return;
    setState(() {
      _source = next;
      _frozenJpeg = null;
      _dets = const [];
      _frameW = 0;
      _frameH = 0;
      _aiError = null;
    });
    await _savePrefs();
    if (next == _VideoSource.phoneCamera) {
      await _stopRtsp(keepUserIntent: false);
      if (widget.active) await _initCamera();
    } else {
      await _disposeCamera();
      if (widget.active && _rtspUrlCtrl.text.trim().isNotEmpty) {
        await _connectRtsp();
      }
    }
  }

  // -------------------- PHONE CAMERA --------------------

  Future<void> _initCamera({int? preferredIndex}) async {
    if (_initializingCam || _source != _VideoSource.phoneCamera) return;
    _initializingCam = true;
    final epoch = ++_camEpoch;
    try {
      if (mounted) setState(() => _camError = null);
      if (_cameras.isEmpty) {
        _cameras = await availableCameras();
      }
      if (!mounted ||
          epoch != _camEpoch ||
          _source != _VideoSource.phoneCamera) {
        return;
      }
      if (_cameras.isEmpty) {
        setState(() => _camError = 'Không tìm thấy camera trên điện thoại');
        return;
      }

      if (preferredIndex != null) {
        _camIndex = preferredIndex % _cameras.length;
      } else {
        final backIdx = _cameras.indexWhere(
          (c) => c.lensDirection == CameraLensDirection.back,
        );
        if (backIdx >= 0) _camIndex = backIdx;
      }

      final desc = _cameras[_camIndex];
      final formats = Platform.isIOS
          ? const [ImageFormatGroup.bgra8888, ImageFormatGroup.yuv420]
          : const [ImageFormatGroup.yuv420, ImageFormatGroup.bgra8888];

      CameraController? ctrl;
      Object? lastErr;
      for (final fmt in formats) {
        final c = CameraController(
          desc,
          ResolutionPreset.medium,
          enableAudio: false,
          imageFormatGroup: fmt,
        );
        try {
          await c.initialize();
          ctrl = c;
          break;
        } catch (e) {
          lastErr = e;
          await c.dispose();
        }
      }

      if (ctrl == null) {
        throw lastErr ?? StateError('Không thể khởi tạo camera');
      }
      if (!mounted ||
          epoch != _camEpoch ||
          !widget.active ||
          _source != _VideoSource.phoneCamera) {
        await ctrl.dispose();
        return;
      }

      final prev = _cam;
      _cam = ctrl;
      _torchOn = false;
      if (prev != null) {
        await _stopCamStreamOn(prev);
        await prev.dispose();
      }

      if (mounted) setState(() => _camError = null);
      if (_frozenJpeg == null) {
        await _startCamStream();
      }
    } catch (e) {
      if (mounted && epoch == _camEpoch) {
        setState(() => _camError = 'Lỗi camera điện thoại: $e');
      }
    } finally {
      _initializingCam = false;
    }
  }

  Future<void> _disposeCamera() async {
    _camEpoch++;
    final cam = _cam;
    _cam = null;
    _streamingCam = false;
    _torchOn = false;
    if (cam != null) {
      await _stopCamStreamOn(cam);
      try {
        await cam.dispose();
      } catch (_) {}
    }
    if (mounted) setState(() {});
  }

  Future<void> _startCamStream() async {
    final cam = _cam;
    if (cam == null || !cam.value.isInitialized || _streamingCam) return;
    try {
      await cam.startImageStream(_onCameraFrame);
      _streamingCam = true;
    } catch (e) {
      if (mounted) {
        setState(() => _camError = 'Không đọc được stream camera: $e');
      }
    }
  }

  Future<void> _stopCamStreamOn(CameraController cam) async {
    try {
      if (cam.value.isStreamingImages) {
        await cam.stopImageStream();
      }
    } catch (_) {}
  }

  Future<void> _stopCamStream() async {
    final cam = _cam;
    _streamingCam = false;
    if (cam != null) {
      await _stopCamStreamOn(cam);
    }
  }

  void _onCameraFrame(CameraImage image) {
    if (!mounted ||
        _source != _VideoSource.phoneCamera ||
        !_detectOn ||
        !_aiReady ||
        _processing ||
        _frozenJpeg != null) {
      return;
    }
    final now = DateTime.now();
    if (now.difference(_lastStreamSample) < _minInferGap) return;
    _lastStreamSample = now;
    _processing = true;
    _processPhoneFrame(image).whenComplete(() => _processing = false);
  }

  Future<void> _processPhoneFrame(CameraImage image) async {
    final cam = _cam;
    if (cam == null || !cam.value.isInitialized) return;

    try {
      final rot = cameraRotationDegrees(
        cam.description,
        cam.value.deviceOrientation,
      );
      final isFront = cam.description.lensDirection == CameraLensDirection.front;
      final frame = cameraImageToRgba(
        image,
        maxSide: 320,
        rotationDegrees: rot,
        mirrorHorizontal: isFront,
      );
      if (frame == null) return;

      final sw = Stopwatch()..start();
      final dets = FireNcnn.instance.detect(
        frame.bytes,
        frame.width,
        frame.height,
        conf: _conf,
      );
      sw.stop();

      if (!mounted ||
          _frozenJpeg != null ||
          _source != _VideoSource.phoneCamera) {
        return;
      }
      setState(() {
        _frameW = frame.width;
        _frameH = frame.height;
        _framesProcessed++;
        _lastInferMs = sw.elapsedMilliseconds;
        _lastInferAt = DateTime.now();
        _dets = dets ?? const [];
        _aiError = dets == null ? FireNcnn.instance.lastError : null;
      });
      if (dets != null) {
        _handleFireDetections(dets, immediate: false);
      }
    } catch (e) {
      if (mounted) setState(() => _aiError = e.toString());
    }
  }

  Future<void> _switchPhoneLens() async {
    if (_cameras.length < 2 || _initializingCam) return;
    final next = (_camIndex + 1) % _cameras.length;
    setState(() {
      _frozenJpeg = null;
      _dets = const [];
    });
    await _disposeCamera();
    await _initCamera(preferredIndex: next);
  }

  Future<void> _toggleTorch() async {
    final cam = _cam;
    if (cam == null || !cam.value.isInitialized) return;
    if (cam.description.lensDirection == CameraLensDirection.front) return;
    final next = !_torchOn;
    try {
      await cam.setFlashMode(next ? FlashMode.torch : FlashMode.off);
      if (mounted) setState(() => _torchOn = next);
    } catch (e) {
      if (mounted) setState(() => _camError = 'Đèn flash không khả dụng: $e');
    }
  }

  // -------------------- RTSP STREAM --------------------

  void _ensureRtspPlayer() {
    if (_rtspPlayer != null) return;
    final player = Player(
      configuration: const PlayerConfiguration(logLevel: MPVLogLevel.warn),
    );
    final ctrl = VideoController(player);

    _rtspPlaySub = player.stream.playing.listen((playing) {
      if (!mounted) return;
      setState(() {
        _rtspPlaying = playing;
        if (playing) _rtspConnecting = false;
      });
    });
    _rtspBufSub = player.stream.buffering.listen((buf) {
      if (!mounted) return;
      setState(() => _rtspBuffering = buf);
    });
    _rtspWSub = player.stream.width.listen((w) {
      if (!mounted || w == null || w <= 0) return;
      setState(() => _rtspVideoW = w);
    });
    _rtspHSub = player.stream.height.listen((h) {
      if (!mounted || h == null || h <= 0) return;
      setState(() => _rtspVideoH = h);
    });
    _rtspErrSub = player.stream.error.listen((err) {
      if (!mounted || err.trim().isEmpty) return;
      setState(() {
        _rtspError = 'RTSP lỗi: $err';
        _rtspConnecting = false;
      });
    });

    _rtspPlayer = player;
    _rtspCtrl = ctrl;
  }

  Future<void> _connectRtsp() async {
    final url = _rtspUrlCtrl.text.trim();
    if (url.isEmpty) {
      setState(() => _rtspError = 'Vui lòng nhập link RTSP (vd: rtsp://...)');
      return;
    }
    final uri = Uri.tryParse(url);
    if (uri == null || !uri.hasScheme) {
      setState(() => _rtspError = 'Link RTSP không hợp lệ');
      return;
    }

    FocusScope.of(context).unfocus();
    await _savePrefs();
    _ensureRtspPlayer();

    final player = _rtspPlayer!;
    setState(() {
      _rtspUserStarted = true;
      _rtspConnecting = true;
      _rtspError = null;
      _frozenJpeg = null;
      _dets = const [];
    });

    try {
      final platform = player.platform;
      if (platform is NativePlayer) {
        await platform.setProperty('cache', 'no');
        await platform.setProperty('audio', 'no');
        await platform.setProperty('network-timeout', '8');
        await platform.setProperty(
          'demuxer-lavf-o',
          _rtspTcp ? 'rtsp_transport=tcp' : 'rtsp_transport=udp,tcp',
        );
      }
      await player.open(Media(url), play: true);
      _startRtspTimer();
    } catch (e) {
      if (mounted) {
        setState(() {
          _rtspConnecting = false;
          _rtspError = 'Không mở được RTSP: $e';
        });
      }
    }
  }

  void _startRtspTimer() {
    _rtspTimer?.cancel();
    _rtspTimer = Timer.periodic(_rtspInferGap, (_) {
      _inferRtspFrame();
    });
  }

  Future<void> _stopRtsp({required bool keepUserIntent}) async {
    _rtspTimer?.cancel();
    _rtspTimer = null;
    if (!keepUserIntent) _rtspUserStarted = false;
    _rtspConnecting = false;
    _rtspPlaying = false;
    _rtspBuffering = false;
    try {
      await _rtspPlayer?.stop();
    } catch (_) {}
    if (mounted) setState(() {});
  }

  Future<void> _disposeRtspCompletely() async {
    _rtspTimer?.cancel();
    _rtspTimer = null;
    await _rtspPlaySub?.cancel();
    await _rtspBufSub?.cancel();
    await _rtspErrSub?.cancel();
    await _rtspWSub?.cancel();
    await _rtspHSub?.cancel();
    try {
      await _rtspPlayer?.dispose();
    } catch (_) {}
    _rtspPlayer = null;
    _rtspCtrl = null;
  }

  Future<void> _inferRtspFrame() async {
    if (!mounted ||
        _source != _VideoSource.rtsp ||
        !_detectOn ||
        !_aiReady ||
        _processing ||
        _frozenJpeg != null) {
      return;
    }
    final player = _rtspPlayer;
    if (player == null || !_rtspPlaying) return;

    _processing = true;
    try {
      RgbaFrame? frame;
      final w = player.state.width ?? _rtspVideoW;
      final h = player.state.height ?? _rtspVideoH;

      if (w > 0 && h > 0) {
        final rawBgra = await player.screenshot(format: null);
        if (rawBgra != null) {
          frame = bgraBufferToRgba(rawBgra, w, h, maxSide: 320);
        }
      }
      if (frame == null) {
        final jpg = await player.screenshot(format: 'image/jpeg');
        if (jpg != null) {
          final decoded = jpegToRgba(jpg, maxSide: 320);
          if (decoded != null) {
            frame = RgbaFrame(decoded.rgba, decoded.width, decoded.height);
          }
        }
      }
      if (frame == null) return;

      final sw = Stopwatch()..start();
      final dets = FireNcnn.instance.detect(
        frame.bytes,
        frame.width,
        frame.height,
        conf: _conf,
      );
      sw.stop();

      if (!mounted || _frozenJpeg != null || _source != _VideoSource.rtsp) {
        return;
      }
      setState(() {
        _frameW = frame!.width;
        _frameH = frame.height;
        _framesProcessed++;
        _lastInferMs = sw.elapsedMilliseconds;
        _lastInferAt = DateTime.now();
        _dets = dets ?? const [];
        _aiError = dets == null ? FireNcnn.instance.lastError : null;
      });
      if (dets != null) {
        _handleFireDetections(dets, immediate: false);
      }
    } catch (e) {
      if (mounted) setState(() => _aiError = e.toString());
    } finally {
      _processing = false;
    }
  }

  // -------------------- FIRE ALARM + GATEWAY CAMFIRE --------------------

  void _handleFireDetections(
    List<FireDetection> dets, {
    required bool immediate,
  }) {
    final hasFire = dets.any((d) => d.isFire);
    final hasSmoke = dets.any((d) => d.isSmoke);
    final triggered = hasFire || (_triggerOnSmoke && hasSmoke);

    if (triggered) {
      _fireStreak++;
      _lastFireSeenAt = DateTime.now();
      _cooldownTimer?.cancel();

      // Feedback trên điện thoại ngay lập tức
      final now = DateTime.now();
      if (_lastMobileFeedbackAt == null ||
          now.difference(_lastMobileFeedbackAt!) > const Duration(seconds: 2)) {
        _lastMobileFeedbackAt = now;
        ComboAlert.instance.playMobileAlarmFeedback();
      }

      // Chống nhiễu: 2 khung liên tiếp, hoặc điểm lửa đạt ngưỡng báo, hoặc ảnh chụp
      final topFire = dets.where((d) => d.isFire || (_triggerOnSmoke && d.isSmoke)).fold<double>(
            0.0,
            (best, d) => d.score > best ? d.score : best,
          );
      final shouldLatch = immediate || _fireStreak >= 2 || topFire >= _fireAlarm;

      if (_autoTriggerGateway && shouldLatch && !_alarmLatched) {
        _alarmLatched = true;
        final pct = (topFire * 100).round();
        context.read<MqttService>().publishCamfire(
              true,
              reason:
                  'Camera AI NCNN phát hiện ${hasFire ? "LỬA" : "KHÓI"} ($pct%) → Bật còi & LED',
            );
      }
    } else {
      _fireStreak = 0;
      if (_alarmLatched && _autoClearAfterCooldown && _lastFireSeenAt != null) {
        _cooldownTimer ??= Timer(_autoClearDelay, () {
          _cooldownTimer = null;
          if (!mounted) return;
          if (_lastFireSeenAt != null &&
              DateTime.now().difference(_lastFireSeenAt!) >= _autoClearDelay) {
            _clearGatewayAlarm();
          }
        });
      }
    }
  }

  void _clearGatewayAlarm() {
    _cooldownTimer?.cancel();
    _cooldownTimer = null;
    _fireStreak = 0;
    _alarmLatched = false;
    context.read<MqttService>().publishCamfire(
          false,
          reason: 'Đã hết lửa — Tắt còi & LED Gateway',
        );
    if (mounted) setState(() {});
  }

  // -------------------- SNAP / RESUME --------------------

  Future<void> _snapAndDetect() async {
    if (_processing) return;
    _processing = true;
    try {
      Uint8List? jpegBytes;
      if (_source == _VideoSource.phoneCamera) {
        final cam = _cam;
        if (cam == null || !cam.value.isInitialized) return;
        await _stopCamStream();
        final xfile = await cam.takePicture();
        jpegBytes = await xfile.readAsBytes();
      } else {
        final player = _rtspPlayer;
        if (player == null || !_rtspPlaying) return;
        jpegBytes = await player.screenshot(format: 'image/jpeg');
      }

      if (jpegBytes == null) {
        if (mounted) setState(() => _aiError = 'Không chụp được frame hiện tại');
        return;
      }
      final decoded = jpegToRgba(jpegBytes, maxSide: 320);
      if (decoded == null) {
        if (mounted) setState(() => _aiError = 'Không giải mã được ảnh chụp');
        return;
      }

      List<FireDetection> dets = const [];
      var inferMs = 0;
      if (_aiReady) {
        final sw = Stopwatch()..start();
        final res = FireNcnn.instance.detect(
          decoded.rgba,
          decoded.width,
          decoded.height,
          conf: _conf,
        );
        sw.stop();
        inferMs = sw.elapsedMilliseconds;
        if (res != null) {
          dets = res;
        } else if (mounted) {
          setState(() => _aiError = FireNcnn.instance.lastError);
        }
      }

      if (!mounted) return;
      setState(() {
        _frozenJpeg = jpegBytes;
        _frameW = decoded.width;
        _frameH = decoded.height;
        _framesProcessed++;
        _lastInferMs = inferMs;
        _lastInferAt = DateTime.now();
        _dets = dets;
        _aiError = null;
      });
      if (_aiReady) {
        _handleFireDetections(dets, immediate: true);
      }
    } catch (e) {
      if (mounted) setState(() => _aiError = 'Chụp ảnh lỗi: $e');
    } finally {
      _processing = false;
    }
  }

  Future<void> _resumeLive() async {
    if (!mounted) return;
    setState(() {
      _frozenJpeg = null;
      _dets = const [];
    });
    if (_source == _VideoSource.phoneCamera) {
      if (_cam == null || !_cam!.value.isInitialized) {
        await _initCamera(preferredIndex: _camIndex);
      } else {
        await _startCamStream();
      }
    } else {
      if (!_rtspPlaying && _rtspUrlCtrl.text.trim().isNotEmpty) {
        await _connectRtsp();
      } else {
        _startRtspTimer();
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _cooldownTimer?.cancel();
    _rtspUrlCtrl.dispose();
    _disposeCamera();
    _disposeRtspCompletely();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final mqtt = context.watch<MqttService>();
    final cam = _cam;
    final camReady = cam != null && cam.value.isInitialized;
    final isBack = !camReady ||
        cam.description.lensDirection == CameraLensDirection.back;
    final isPhone = _source == _VideoSource.phoneCamera;
    final canSnap = isPhone ? camReady : _rtspPlaying;
    final timeFmt = DateFormat('HH:mm:ss');

    final fireCount = _dets.where((d) => d.isFire).length;
    final smokeCount = _dets.where((d) => d.isSmoke).length;
    final gatewayAlarmOn = mqtt.state.camfireAlert || _alarmLatched;

    final isPortrait =
        MediaQuery.of(context).orientation == Orientation.portrait;
    double previewAspect = isPhone ? 3 / 4 : 16 / 9;
    if (_frozenJpeg != null && _frameW > 0 && _frameH > 0) {
      previewAspect = _frameW / _frameH;
    } else if (isPhone && camReady && cam.value.aspectRatio > 0) {
      previewAspect =
          isPortrait ? (1 / cam.value.aspectRatio) : cam.value.aspectRatio;
    } else if (!isPhone && _rtspVideoW > 0 && _rtspVideoH > 0) {
      previewAspect = _rtspVideoW / _rtspVideoH;
    }

    return Scaffold(
      appBar: AppBar(
        title: const Text('Camera AI Nhận diện Lửa'),
        actions: [
          if (isPhone && camReady && isBack)
            IconButton(
              tooltip: _torchOn ? 'Tắt đèn flash' : 'Bật đèn flash',
              onPressed: _toggleTorch,
              icon: Icon(
                _torchOn ? Icons.flash_on : Icons.flash_off_outlined,
              ),
            ),
          if (isPhone && _cameras.length > 1)
            IconButton(
              tooltip: 'Đổi camera trước/sau',
              onPressed: _initializingCam ? null : _switchPhoneLens,
              icon: const Icon(Icons.cameraswitch_outlined),
            ),
          if (_frozenJpeg == null)
            IconButton(
              tooltip: 'Chụp ảnh phân tích',
              onPressed: canSnap ? _snapAndDetect : null,
              icon: const Icon(Icons.camera_alt_outlined),
            )
          else
            IconButton(
              tooltip: 'Quay trực tiếp',
              onPressed: _resumeLive,
              icon: const Icon(Icons.play_arrow_rounded),
            ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 28),
        children: [
          // Banner cảnh báo lửa đang kêu còi & bật LED
          if (gatewayAlarmOn || fireCount > 0)
            Container(
              margin: const EdgeInsets.only(bottom: 12),
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: AppTheme.danger.withValues(alpha: 0.20),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: AppTheme.danger, width: 1.6),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      const Icon(
                        Icons.local_fire_department_rounded,
                        color: AppTheme.danger,
                        size: 28,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          gatewayAlarmOn
                              ? 'PHÁT HIỆN LỬA — CÒI ĐANG KÊU & LED ĐANG SÁNG!'
                              : 'PHÁT HIỆN LỬA ($fireCount vùng)',
                          style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w800,
                            fontSize: 14,
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (gatewayAlarmOn) ...[
                    const SizedBox(height: 10),
                    FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: AppTheme.surface,
                        foregroundColor: Colors.white,
                      ),
                      onPressed: _clearGatewayAlarm,
                      icon: const Icon(Icons.volume_off_rounded),
                      label: const Text('TẮT CÒI & LED GATEWAY (Camfire=0)'),
                    ),
                  ],
                ],
              ),
            ),

          SegmentedButton<_VideoSource>(
            segments: const [
              ButtonSegment(
                value: _VideoSource.phoneCamera,
                icon: Icon(Icons.smartphone_outlined),
                label: Text('Camera điện thoại'),
              ),
              ButtonSegment(
                value: _VideoSource.rtsp,
                icon: Icon(Icons.cast_connected_outlined),
                label: Text('Link RTSP'),
              ),
            ],
            selected: {_source},
            onSelectionChanged: (sel) => _switchSource(sel.first),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _chip(mqtt.isConnected ? 'MQTT OK' : 'MQTT mất', mqtt.isConnected),
              if (isPhone)
                _chip(
                  camReady ? 'Camera ĐT sẵn sàng' : 'Đang mở camera…',
                  camReady,
                )
              else
                _chip(
                  _rtspPlaying
                      ? (_rtspBuffering ? 'RTSP đang đệm…' : 'RTSP đang phát')
                      : (_rtspConnecting ? 'Đang kết nối RTSP…' : 'RTSP chưa phát'),
                  _rtspPlaying,
                ),
              _chip(_aiReady ? 'NCNN Lửa sẵn sàng' : 'Đang nạp NCNN…', _aiReady),
              if (fireCount > 0) _chip('LỬA: $fireCount', false),
              if (smokeCount > 0) _chip('Khói: $smokeCount', false),
            ],
          ),

          if (!isPhone) ...[
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _rtspUrlCtrl,
                    keyboardType: TextInputType.url,
                    textInputAction: TextInputAction.go,
                    onSubmitted: (_) => _connectRtsp(),
                    decoration: const InputDecoration(
                      labelText: 'Link RTSP',
                      hintText: 'rtsp://user:pass@192.168.1.50:554/stream1',
                      isDense: true,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: _rtspPlaying || _rtspConnecting
                      ? () => _stopRtsp(keepUserIntent: false)
                      : _connectRtsp,
                  child: Text(
                    _rtspPlaying || _rtspConnecting ? 'Dừng' : 'Phát',
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Row(
              children: [
                FilterChip(
                  label: const Text('RTSP over TCP (khuyên dùng Wi-Fi)'),
                  selected: _rtspTcp,
                  onSelected: (v) async {
                    setState(() => _rtspTcp = v);
                    await _savePrefs();
                  },
                ),
              ],
            ),
          ],

          const SizedBox(height: 10),
          AspectRatio(
            aspectRatio: previewAspect,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: const Color(0xFF0A0D12),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(
                  color: fireCount > 0 ? AppTheme.danger : AppTheme.border,
                  width: fireCount > 0 ? 2 : 1,
                ),
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(16),
                child: _buildViewport(isPhone, cam, camReady),
              ),
            ),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _frozenJpeg == null
                      ? (canSnap ? _snapAndDetect : null)
                      : _resumeLive,
                  icon: Icon(
                    _frozenJpeg == null
                        ? Icons.camera_alt_outlined
                        : Icons.videocam_outlined,
                  ),
                  label: Text(
                    _frozenJpeg == null
                        ? 'Chụp 1 ảnh kiểm tra lửa'
                        : 'Tiếp tục camera trực tiếp',
                  ),
                ),
              ),
            ],
          ),

          const SizedBox(height: 8),
          if (isPhone && _camError != null)
            Text(_camError!,
                style: const TextStyle(color: AppTheme.danger, fontSize: 13)),
          if (!isPhone && _rtspError != null)
            Text(_rtspError!,
                style: const TextStyle(color: AppTheme.danger, fontSize: 13)),
          if (_aiError != null)
            Text(_aiError!,
                style: const TextStyle(color: AppTheme.danger, fontSize: 13)),

          if (_frameW > 0 && _frameH > 0)
            Padding(
              padding: const EdgeInsets.only(top: 4, bottom: 6),
              child: Text(
                '$_frameW×$_frameH · ${_lastInferMs}ms · frame #$_framesProcessed'
                '${_lastInferAt != null ? ' · ${timeFmt.format(_lastInferAt!)}' : ''}'
                '${_dets.isNotEmpty ? ' · ${_dets.length} phát hiện' : ''}',
                style: const TextStyle(color: AppTheme.textMuted, fontSize: 12),
              ),
            ),

          if (_dets.isNotEmpty) ...[
            const SizedBox(height: 6),
            ..._dets.take(6).map((d) {
              final color = _palette[d.classIndex % _palette.length];
              return Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Row(
                  children: [
                    Container(
                      width: 10,
                      height: 10,
                      decoration: BoxDecoration(
                        color: color,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '${d.viLabel} · ${(d.score * 100).toStringAsFixed(0)}%',
                        style: const TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              );
            }),
          ],

          const Divider(height: 24),
          SwitchListTile.adaptive(
            contentPadding: EdgeInsets.zero,
            title: const Text('Nhận diện lửa AI NCNN on-device'),
            subtitle: const Text(
              'YOLOv8n Fire/Smoke (320×320 NCNN) trực tiếp trên điện thoại',
              style: TextStyle(fontSize: 12, color: AppTheme.textMuted),
            ),
            value: _detectOn,
            activeTrackColor: AppTheme.primary,
            onChanged: _aiReady
                ? (v) => setState(() {
                      _detectOn = v;
                      if (!v) _dets = const [];
                    })
                : null,
          ),
          SwitchListTile.adaptive(
            contentPadding: EdgeInsets.zero,
            title: const Text('Tự bật còi & LED Gateway khi thấy lửa'),
            subtitle: const Text(
              'Gửi MQTT "1" → topic Camfire (GPIO13 còi + GPIO25 LED)',
              style: TextStyle(fontSize: 12, color: AppTheme.textMuted),
            ),
            value: _autoTriggerGateway,
            activeTrackColor: AppTheme.danger,
            onChanged: (v) => setState(() => _autoTriggerGateway = v),
          ),
          SwitchListTile.adaptive(
            contentPadding: EdgeInsets.zero,
            title: const Text('Tự tắt còi sau 8 giây hết lửa'),
            subtitle: const Text(
              'Gửi "0" lên Camfire khi không còn thấy lửa trong 8 giây',
              style: TextStyle(fontSize: 12, color: AppTheme.textMuted),
            ),
            value: _autoClearAfterCooldown,
            activeTrackColor: AppTheme.ok,
            onChanged: (v) => setState(() => _autoClearAfterCooldown = v),
          ),
          SwitchListTile.adaptive(
            contentPadding: EdgeInsets.zero,
            title: const Text('Báo động cả khi phát hiện Khói'),
            value: _triggerOnSmoke,
            activeTrackColor: AppTheme.warn,
            onChanged: (v) => setState(() => _triggerOnSmoke = v),
          ),
          Row(
            children: [
              Text(
                'Ngưỡng tin cậy: ${(_conf * 100).round()}%',
                style: const TextStyle(fontSize: 13, color: AppTheme.textMuted),
              ),
              Expanded(
                child: Slider(
                  value: _conf,
                  min: 0.20,
                  max: 0.80,
                  divisions: 12,
                  activeColor: AppTheme.primary,
                  label: '${(_conf * 100).round()}%',
                  onChanged: (v) => setState(() => _conf = v),
                ),
              ),
            ],
          ),
          const Text(
            'Chỉ hiện khung khi điểm nhận diện đạt mức này.',
            style: TextStyle(fontSize: 12, color: AppTheme.textMuted),
          ),
          Row(
            children: [
              Text(
                'Ngưỡng báo lửa: ${(_fireAlarm * 100).round()}%',
                style: const TextStyle(fontSize: 13, color: AppTheme.textMuted),
              ),
              Expanded(
                child: Slider(
                  value: _fireAlarm,
                  min: 0.30,
                  max: 0.90,
                  divisions: 12,
                  activeColor: AppTheme.danger,
                  label: '${(_fireAlarm * 100).round()}%',
                  onChanged: (v) {
                    setState(() => _fireAlarm = v);
                    _savePrefs();
                  },
                ),
              ),
            ],
          ),
          const Text(
            'Lửa đạt mức này thì bật còi ngay. Thấp hơn thì cần 2 khung hình liên tiếp.',
            style: TextStyle(fontSize: 12, color: AppTheme.textMuted),
          ),
        ],
      ),
    );
  }

  Widget _buildViewport(bool isPhone, CameraController? cam, bool camReady) {
    if (_frozenJpeg != null) {
      return Stack(
        fit: StackFit.expand,
        children: [
          Image.memory(
            _frozenJpeg!,
            fit: BoxFit.contain,
            gaplessPlayback: true,
          ),
          if (_detectOn && _dets.isNotEmpty && _frameW > 0)
            CustomPaint(
              painter: _DetPainter(
                dets: _dets,
                imageW: _frameW.toDouble(),
                imageH: _frameH.toDouble(),
                palette: _palette,
              ),
            ),
        ],
      );
    }

    if (isPhone) {
      if (camReady && cam != null) {
        return Stack(
          fit: StackFit.expand,
          children: [
            CameraPreview(cam),
            if (_detectOn && _dets.isNotEmpty && _frameW > 0)
              CustomPaint(
                painter: _DetPainter(
                  dets: _dets,
                  imageW: _frameW.toDouble(),
                  imageH: _frameH.toDouble(),
                  palette: _palette,
                ),
              ),
          ],
        );
      }
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_camError == null)
                const CircularProgressIndicator(color: AppTheme.primary),
              const SizedBox(height: 12),
              Text(
                _camError ?? 'Đang khởi tạo camera điện thoại…',
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: AppTheme.textMuted,
                  height: 1.4,
                ),
              ),
              if (_camError != null) ...[
                const SizedBox(height: 12),
                FilledButton.icon(
                  onPressed: () => _initCamera(preferredIndex: _camIndex),
                  icon: const Icon(Icons.refresh),
                  label: const Text('Thử lại'),
                ),
              ],
            ],
          ),
        ),
      );
    }

    if (_rtspCtrl != null && (_rtspPlaying || _rtspConnecting)) {
      return Stack(
        fit: StackFit.expand,
        children: [
          Video(
            controller: _rtspCtrl!,
            controls: NoVideoControls,
            fit: BoxFit.contain,
          ),
          if (_rtspConnecting && !_rtspPlaying)
            const Center(
              child: CircularProgressIndicator(color: AppTheme.primary),
            ),
          if (_detectOn && _dets.isNotEmpty && _frameW > 0)
            IgnorePointer(
              child: CustomPaint(
                painter: _DetPainter(
                  dets: _dets,
                  imageW: _frameW.toDouble(),
                  imageH: _frameH.toDouble(),
                  palette: _palette,
                ),
              ),
            ),
        ],
      );
    }

    return const Center(
      child: Padding(
        padding: EdgeInsets.all(24),
        child: Text(
          'Nhập link RTSP ở trên rồi nhấn "Phát"\n'
          'Ví dụ: rtsp://admin:123456@192.168.1.50:554/stream1',
          textAlign: TextAlign.center,
          style: TextStyle(color: AppTheme.textMuted, height: 1.45),
        ),
      ),
    );
  }

  Widget _chip(String label, bool ok) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: (ok ? AppTheme.ok : AppTheme.danger).withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w700,
          color: ok ? AppTheme.ok : AppTheme.danger,
        ),
      ),
    );
  }
}

class _DetPainter extends CustomPainter {
  _DetPainter({
    required this.dets,
    required this.imageW,
    required this.imageH,
    required this.palette,
  });

  final List<FireDetection> dets;
  final double imageW;
  final double imageH;
  final List<Color> palette;

  @override
  void paint(Canvas canvas, Size size) {
    if (imageW <= 0 || imageH <= 0) return;
    final fitted = applyBoxFit(BoxFit.contain, Size(imageW, imageH), size);
    final dest = Alignment.center.inscribe(fitted.destination, Offset.zero & size);
    final sx = dest.width / imageW;
    final sy = dest.height / imageH;

    final textPainter = TextPainter(textDirection: ui.TextDirection.ltr);

    for (final d in dets) {
      final color = palette[d.classIndex % palette.length];
      final rect = Rect.fromLTRB(
        dest.left + d.x1 * sx,
        dest.top + d.y1 * sy,
        dest.left + d.x2 * sx,
        dest.top + d.y2 * sy,
      );
      final paint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = d.isFire ? 3.2 : 2.2
        ..color = color;
      canvas.drawRRect(
        RRect.fromRectAndRadius(rect, const Radius.circular(6)),
        paint,
      );

      final label = '${d.viLabel} ${(d.score * 100).toStringAsFixed(0)}%';
      textPainter.text = TextSpan(
        text: label,
        style: TextStyle(
          color: Colors.white,
          fontSize: 12,
          fontWeight: FontWeight.w700,
          backgroundColor: color.withValues(alpha: 0.90),
        ),
      );
      textPainter.layout(maxWidth: dest.width);
      final ty =
          (rect.top - textPainter.height - 2).clamp(dest.top, dest.bottom);
      textPainter.paint(canvas, Offset(rect.left, ty));
    }
  }

  @override
  bool shouldRepaint(covariant _DetPainter oldDelegate) {
    return oldDelegate.dets != dets ||
        oldDelegate.imageW != imageW ||
        oldDelegate.imageH != imageH;
  }
}
