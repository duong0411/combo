import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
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
  static const _prefConf = 'combo_fire_conf';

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

  // 0 = fire (đỏ), 1 = smoke (vàng) — khớp YOLOv8x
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
    final savedConf = prefs.getDouble(_prefConf);
    if (!mounted) return;
    setState(() {
      _source = savedSrc == 'rtsp'
          ? _VideoSource.rtsp
          : _VideoSource.phoneCamera;
      _rtspUrlCtrl.text = savedUrl;
      _rtspTcp = savedTcp;
      if (savedConf != null) {
        _conf = savedConf.clamp(0.20, 0.80).toDouble();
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
    await prefs.setDouble(_prefConf, _conf);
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
        maxSide: 640,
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
          frame = bgraBufferToRgba(rawBgra, w, h, maxSide: 640);
        }
      }
      if (frame == null) {
        final jpg = await player.screenshot(format: 'image/jpeg');
        if (jpg != null) {
          final decoded = jpegToRgba(jpg, maxSide: 640);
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
      final shouldLatch = immediate || _fireStreak >= 2 || topFire >= _conf;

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
      final decoded = jpegToRgba(jpegBytes, maxSide: 640);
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
    final fireCount = _dets.where((d) => d.isFire).length;
    final smokeCount = _dets.where((d) => d.isSmoke).length;
    final gatewayAlarmOn = mqtt.state.camfireAlert || _alarmLatched;
    final alarm = gatewayAlarmOn || fireCount > 0;
    final errorText = isPhone ? _camError : _rtspError;

    var headline = 'Đang theo dõi';
    var headlineColor = AppTheme.ok;
    if (_frozenJpeg != null) {
      headline = 'Ảnh đã chụp';
      headlineColor = AppTheme.info;
    } else if (!isPhone && _rtspBuffering) {
      headline = 'Đang đệm hình';
      headlineColor = AppTheme.warn;
    } else if (!_aiReady) {
      headline = 'Đang nạp mô hình';
      headlineColor = AppTheme.warn;
    } else if (!mqtt.isConnected) {
      headline = 'Mất kết nối thiết bị';
      headlineColor = AppTheme.warn;
    }
    if (fireCount > 0) {
      headline = fireCount == 1 ? 'Thấy lửa' : 'Thấy lửa · $fireCount';
      headlineColor = AppTheme.danger;
    } else if (smokeCount > 0) {
      headline = smokeCount == 1 ? 'Thấy khói' : 'Thấy khói · $smokeCount';
      headlineColor = AppTheme.warn;
    }

    return Scaffold(
      backgroundColor: const Color(0xFF07090C),
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 4, 2),
              child: Row(
                children: [
                  const Expanded(
                    child: Text(
                      'Nhận diện lửa',
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w800,
                        letterSpacing: -0.3,
                      ),
                    ),
                  ),
                  if (isPhone && camReady && isBack)
                    IconButton(
                      tooltip: _torchOn ? 'Tắt đèn' : 'Bật đèn',
                      onPressed: _toggleTorch,
                      icon: Icon(
                        _torchOn
                            ? Icons.flash_on_rounded
                            : Icons.flash_off_outlined,
                      ),
                    ),
                  if (isPhone && _cameras.length > 1)
                    IconButton(
                      tooltip: 'Đổi camera',
                      onPressed: _initializingCam ? null : _switchPhoneLens,
                      icon: const Icon(Icons.cameraswitch_outlined),
                    ),
                  IconButton(
                    tooltip: 'Cài đặt',
                    onPressed: _openSettings,
                    icon: const Icon(Icons.tune_rounded),
                  ),
                ],
              ),
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 6, 12, 8),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(24),
                    border: Border.all(
                      color: alarm ? AppTheme.danger : AppTheme.border,
                      width: alarm ? 1.6 : 1,
                    ),
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(23),
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        const ColoredBox(color: Color(0xFF0A0D12)),
                        _buildViewport(isPhone, cam, camReady),
                        Positioned(
                          top: 12,
                          left: 12,
                          child: _statusPill(headline, headlineColor),
                        ),
                        if (errorText != null || _aiError != null)
                          Positioned(
                            top: 52,
                            left: 12,
                            right: 12,
                            child: _errorBanner(errorText ?? _aiError!),
                          ),
                        if (alarm)
                          Positioned(
                            left: 12,
                            right: 12,
                            bottom: 12,
                            child: _alarmCard(gatewayAlarmOn, fireCount),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            _dock(isPhone: isPhone, canSnap: canSnap),
          ],
        ),
      ),
    );
  }

  Widget _statusPill(String text, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.58),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: 0.85)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 6),
          Text(
            text,
            style: const TextStyle(
              color: Colors.white,
              fontWeight: FontWeight.w700,
              fontSize: 12,
            ),
          ),
        ],
      ),
    );
  }

  Widget _alarmCard(bool gatewayOn, int fireCount) {
    return Material(
      color: AppTheme.danger,
      borderRadius: BorderRadius.circular(16),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
        child: Row(
          children: [
            const Icon(Icons.local_fire_department_rounded, color: Colors.white),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                gatewayOn
                    ? 'Còi đang kêu'
                    : (fireCount == 1 ? 'Thấy lửa' : 'Thấy lửa · $fireCount'),
                style: const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
            if (gatewayOn)
              TextButton(
                onPressed: _clearGatewayAlarm,
                style: TextButton.styleFrom(foregroundColor: Colors.white),
                child: const Text('Tắt còi'),
              ),
          ],
        ),
      ),
    );
  }

  Widget _errorBanner(String message) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Text(
          message,
          style: const TextStyle(color: Colors.white, fontSize: 13),
        ),
      ),
    );
  }

  Widget _dock({required bool isPhone, required bool canSnap}) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: AppTheme.surface,
          borderRadius: BorderRadius.circular(22),
          border: Border.all(color: AppTheme.border),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Expanded(child: _sourceToggle()),
                  const SizedBox(width: 12),
                  _shutter(canSnap),
                ],
              ),
              if (!isPhone) ...[
                const SizedBox(height: 8),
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
                          hintText: 'rtsp://192.168.1.50:554/stream',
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
                Align(
                  alignment: Alignment.centerLeft,
                  child: FilterChip(
                    label: const Text('Ưu tiên TCP'),
                    selected: _rtspTcp,
                    onSelected: (v) async {
                      setState(() => _rtspTcp = v);
                      await _savePrefs();
                    },
                  ),
                ),
              ],
              Row(
                children: [
                  Text(
                    'Ngưỡng ${(_conf * 100).round()}%',
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Expanded(
                    child: Slider(
                      value: _conf,
                      min: 0.20,
                      max: 0.80,
                      divisions: 12,
                      activeColor: AppTheme.primary,
                      label: '${(_conf * 100).round()}%',
                      onChanged: (v) {
                        setState(() => _conf = v);
                        _savePrefs();
                      },
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _sourceToggle() {
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: AppTheme.surfaceAlt,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        children: [
          _sourceChip(_VideoSource.phoneCamera, 'Điện thoại'),
          _sourceChip(_VideoSource.rtsp, 'RTSP'),
        ],
      ),
    );
  }

  Widget _sourceChip(_VideoSource source, String label) {
    final selected = _source == source;
    return Expanded(
      child: Material(
        color: selected
            ? AppTheme.primary.withValues(alpha: 0.2)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(11),
        child: InkWell(
          borderRadius: BorderRadius.circular(11),
          onTap: selected ? null : () => _switchSource(source),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Text(
              label,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontWeight: FontWeight.w700,
                fontSize: 13,
                color: selected ? AppTheme.primary : AppTheme.textMuted,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _shutter(bool canSnap) {
    final frozen = _frozenJpeg != null;
    final enabled = frozen || canSnap;
    return Material(
      color: enabled ? AppTheme.primary : AppTheme.surfaceAlt,
      shape: const CircleBorder(),
      elevation: enabled ? 2 : 0,
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: !enabled ? null : (frozen ? _resumeLive : _snapAndDetect),
        child: SizedBox(
          width: 56,
          height: 56,
          child: Icon(
            frozen ? Icons.videocam_rounded : Icons.camera_alt_rounded,
            color: enabled ? Colors.white : AppTheme.textMuted,
          ),
        ),
      ),
    );
  }

  void _openSettings() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppTheme.surface,
      showDragHandle: true,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setSheet) {
            void toggle(VoidCallback change) {
              setState(change);
              setSheet(() {});
            }

            return Padding(
              padding: EdgeInsets.fromLTRB(
                8,
                0,
                8,
                12 + MediaQuery.paddingOf(ctx).bottom,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Padding(
                    padding: EdgeInsets.fromLTRB(16, 0, 16, 4),
                    child: Text(
                      'Cài đặt cảnh báo',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Text(
                      _lastInferAt == null
                          ? 'Chưa có lần quét nào'
                          : 'Lần quét gần nhất $_lastInferMs ms · khung $_framesProcessed',
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppTheme.textMuted,
                      ),
                    ),
                  ),
                  SwitchListTile.adaptive(
                    title: const Text('Nhận diện trên máy'),
                    subtitle: const Text('YOLOv8x chạy ngay trên điện thoại'),
                    value: _detectOn,
                    activeTrackColor: AppTheme.primary,
                    onChanged: _aiReady
                        ? (v) => toggle(() {
                              _detectOn = v;
                              if (!v) _dets = const [];
                            })
                        : null,
                  ),
                  SwitchListTile.adaptive(
                    title: const Text('Bật còi khi thấy lửa'),
                    subtitle: const Text('Gửi lệnh bật còi và đèn gateway'),
                    value: _autoTriggerGateway,
                    activeTrackColor: AppTheme.danger,
                    onChanged: (v) =>
                        toggle(() => _autoTriggerGateway = v),
                  ),
                  SwitchListTile.adaptive(
                    title: const Text('Tắt còi sau 8 giây hết lửa'),
                    value: _autoClearAfterCooldown,
                    activeTrackColor: AppTheme.ok,
                    onChanged: (v) =>
                        toggle(() => _autoClearAfterCooldown = v),
                  ),
                  SwitchListTile.adaptive(
                    title: const Text('Báo cả khi thấy khói'),
                    value: _triggerOnSmoke,
                    activeTrackColor: AppTheme.warn,
                    onChanged: (v) => toggle(() => _triggerOnSmoke = v),
                  ),
                ],
              ),
            );
          },
        );
      },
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
                fit: BoxFit.contain,
              ),
            ),
        ],
      );
    }

    if (isPhone) {
      if (camReady && cam != null) {
        return CameraPreview(
          cam,
          child: _detectOn && _dets.isNotEmpty && _frameW > 0
              ? IgnorePointer(
                  child: CustomPaint(
                    painter: _DetPainter(
                      dets: _dets,
                      imageW: _frameW.toDouble(),
                      imageH: _frameH.toDouble(),
                      palette: _palette,
                      fit: BoxFit.cover,
                    ),
                    child: const SizedBox.expand(),
                  ),
                )
              : const SizedBox.expand(),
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
                  fit: BoxFit.contain,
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
          'Nhập link RTSP bên dưới rồi nhấn Phát.\n'
          'Ví dụ: rtsp://admin:123456@192.168.1.50:554/stream1',
          textAlign: TextAlign.center,
          style: TextStyle(color: AppTheme.textMuted, height: 1.45),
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
    required this.fit,
  });

  final List<FireDetection> dets;
  final double imageW;
  final double imageH;
  final List<Color> palette;
  final BoxFit fit;

  @override
  void paint(Canvas canvas, Size size) {
    if (imageW <= 0 || imageH <= 0) return;
    final fitted = applyBoxFit(fit, Size(imageW, imageH), size);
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
        oldDelegate.imageH != imageH ||
        oldDelegate.fit != fit;
  }
}
