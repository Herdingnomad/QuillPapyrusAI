import 'dart:async';
import 'dart:io';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:record/record.dart';

enum AudioRecordingStatus { idle, recording, paused, stopped }

class AudioRecordingState {
  final AudioRecordingStatus status;
  final Duration elapsed;
  final double currentAmplitude;
  final String? recordedFilePath;
  final String? errorMessage;

  const AudioRecordingState({
    this.status = AudioRecordingStatus.idle,
    this.elapsed = Duration.zero,
    this.currentAmplitude = 0.0,
    this.recordedFilePath,
    this.errorMessage,
  });

  bool get isRecording => status == AudioRecordingStatus.recording;
  bool get isPaused => status == AudioRecordingStatus.paused;
  bool get isIdle => status == AudioRecordingStatus.idle;
  bool get isStopped => status == AudioRecordingStatus.stopped;

  AudioRecordingState copyWith({
    AudioRecordingStatus? status,
    Duration? elapsed,
    double? currentAmplitude,
    String? recordedFilePath,
    String? errorMessage,
    bool clearError = false,
    bool clearPath = false,
  }) {
    return AudioRecordingState(
      status: status ?? this.status,
      elapsed: elapsed ?? this.elapsed,
      currentAmplitude: currentAmplitude ?? this.currentAmplitude,
      recordedFilePath: clearPath ? null : (recordedFilePath ?? this.recordedFilePath),
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
    );
  }
}

class AudioRecordingNotifier extends StateNotifier<AudioRecordingState> {
  AudioRecorder? _recorder;
  Timer? _timer;
  StreamSubscription<Amplitude>? _ampSub;

  AudioRecordingNotifier() : super(const AudioRecordingState());

  AudioRecorder _ensureRecorder() => _recorder ??= AudioRecorder();

  Future<bool> startRecording(
    String destinationFilePath, {
    bool forSpeechToText = false,
  }) async {
    if (state.isRecording || state.isPaused) return false;
    try {
      final recorder = _ensureRecorder();
      final hasPermission = await recorder.hasPermission();
      if (!mounted) return false;
      if (!hasPermission) {
        state = state.copyWith(errorMessage: 'Microphone permission denied.');
        return false;
      }

      // Ensure target directory exists
      final targetDir = Directory(p.dirname(destinationFilePath));
      if (!await targetDir.exists()) {
        await targetDir.create(recursive: true);
      }

      // If file already exists, delete it first
      final file = File(destinationFilePath);
      if (await file.exists()) {
        await file.delete();
      }

      final useWavPcm =
          forSpeechToText || destinationFilePath.toLowerCase().endsWith('.wav');

      await recorder.start(
        useWavPcm
            ? const RecordConfig(
                encoder: AudioEncoder.wav,
                sampleRate: 16000,
                numChannels: 1,
              )
            : const RecordConfig(
                encoder: AudioEncoder.aacLc,
                bitRate: 128000,
                sampleRate: 44100,
              ),
        path: destinationFilePath,
      );
      if (!mounted) {
        unawaited(recorder.cancel());
        return false;
      }

      _startTimer();
      _startAmplitudeTracking();

      state = state.copyWith(
        status: AudioRecordingStatus.recording,
        elapsed: Duration.zero,
        currentAmplitude: 0.0,
        recordedFilePath: destinationFilePath,
        clearError: true,
      );

      return true;
    } catch (e) {
      if (mounted) {
        state = state.copyWith(
          status: AudioRecordingStatus.idle,
          errorMessage: 'Failed to start recording: $e',
        );
      }
      return false;
    }
  }

  void _startTimer() {
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && state.isRecording) {
        state = state.copyWith(elapsed: state.elapsed + const Duration(seconds: 1));
      }
    });
  }

  void _startAmplitudeTracking() {
    _ampSub?.cancel();
    final recorder = _recorder;
    if (recorder == null) return;
    _ampSub = recorder.onAmplitudeChanged(const Duration(milliseconds: 100)).listen((amp) {
      if (mounted && state.isRecording) {
        // amp.current is typically in dB (e.g. -160 to 0)
        // Normalize roughly to 0.0 - 1.0 for UI waveforms
        final normalized = ((amp.current + 50.0) / 50.0).clamp(0.0, 1.0);
        state = state.copyWith(currentAmplitude: normalized);
      }
    });
  }

  Future<void> pauseRecording() async {
    try {
      if (state.isRecording) {
        await _recorder?.pause();
        if (mounted) {
          state = state.copyWith(status: AudioRecordingStatus.paused);
        }
      }
    } catch (_) {}
  }

  Future<void> resumeRecording() async {
    try {
      if (state.isPaused) {
        await _recorder?.resume();
        if (mounted) {
          state = state.copyWith(status: AudioRecordingStatus.recording);
        }
      }
    } catch (_) {}
  }

  Future<String?> stopRecording() async {
    if (!state.isRecording && !state.isPaused) return null;
    try {
      _timer?.cancel();
      _ampSub?.cancel();
      final path = await _recorder?.stop();
      if (!mounted) return null;
      final resolvedPath = (path != null && path.isNotEmpty)
          ? path
          : state.recordedFilePath;

      if (resolvedPath == null || resolvedPath.isEmpty) {
        state = state.copyWith(
          status: AudioRecordingStatus.idle,
          clearPath: true,
          errorMessage: 'Recording did not produce an audio file.',
        );
        return null;
      }

      final file = File(resolvedPath);
      if (!await file.exists() || await file.length() <= 0) {
        if (mounted) {
          state = state.copyWith(
            status: AudioRecordingStatus.idle,
            clearPath: true,
            errorMessage:
                'Recording file was missing or empty on disk. Check microphone and storage permissions.',
          );
        }
        return null;
      }

      if (mounted) {
        state = state.copyWith(
          status: AudioRecordingStatus.stopped,
          recordedFilePath: resolvedPath,
          clearError: true,
        );
      }
      return resolvedPath;
    } catch (e) {
      if (mounted) {
        state = state.copyWith(
          status: AudioRecordingStatus.idle,
          clearPath: true,
          errorMessage: 'Failed to stop recording: $e',
        );
      }
      return null;
    }
  }

  Future<void> cancelRecording() async {
    try {
      _timer?.cancel();
      _ampSub?.cancel();
      final path = state.recordedFilePath;
      await _recorder?.cancel();

      if (path != null) {
        final f = File(path);
        if (await f.exists()) {
          try {
            await f.delete();
          } catch (_) {}
        }
      }

      if (mounted) {
        state = const AudioRecordingState();
      }
    } catch (_) {
      if (mounted) {
        state = const AudioRecordingState();
      }
    }
  }

  void reset() {
    _timer?.cancel();
    _ampSub?.cancel();
    if (state.isRecording || state.isPaused) {
      unawaited(_recorder?.cancel().catchError((_) {}));
    }
    state = const AudioRecordingState();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _ampSub?.cancel();
    _recorder?.dispose();
    super.dispose();
  }
}

final audioRecordingProvider = StateNotifierProvider<AudioRecordingNotifier, AudioRecordingState>((ref) {
  return AudioRecordingNotifier();
});
