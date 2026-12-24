package com.silentsave.silentsave.callrecorder

import kotlin.math.abs
import kotlin.math.sqrt
import kotlin.math.tanh

/**
 * Real-time, zero-allocation (after warm-up) voice DSP processor applied to 44.1 kHz
 * mono 16-bit PCM frames before AAC encoding.
 *
 * Stages:
 *  1. Raw input peak measurement (returned pre-DSP so OS digital-zero silence detection works).
 *  2. 1st-order high-pass filter (~100 Hz at 44.1 kHz) to strip DC offset and rumble.
 *  3. Frame RMS with adaptive noise-floor gating to avoid boosting silent room hiss.
 *  4. Asymmetric attack/release AGC with per-sample linear gain ramping (prevents clicks).
 *  5. Soft-knee `tanh` limiter to prevent harsh digital clipping on close-mic speech peaks.
 */
class VoiceAgcProcessor {

    companion object {
        private const val HPF_ALPHA = 0.986f // ~100 Hz cutoff at 44.1 kHz
        private const val TARGET_RMS = 7500f
        private const val MIN_GAIN = 0.75f
        private const val MAX_GAIN = 9.0f
        private const val IDLE_GAIN = 1.0f
        private const val INITIAL_GAIN = 1.5f

        private const val INITIAL_NOISE_FLOOR_RMS = 80f
        private const val MIN_NOISE_FLOOR_RMS = 30f
        private const val MAX_NOISE_FLOOR_RMS = 500f
        private const val NOISE_ADAPT_DOWN = 0.15f
        private const val NOISE_ADAPT_UP = 0.01f
        private const val NOISE_UP_GATE_RATIO = 1.6f
        private const val SPEECH_GATE_RATIO = 2.2f
        private const val MIN_SPEECH_RMS = 140f

        private const val ATTACK_COEFF = 0.45f  // Fast pull-down on sudden loud voice
        private const val RELEASE_COEFF = 0.18f // Smooth boost on quiet speakerphone voice

        private const val LIMITER_KNEE = 24576f   // ~75% of full scale (32767)
        private const val LIMITER_CEILING = 32000f
        private const val LIMITER_HEADROOM = LIMITER_CEILING - LIMITER_KNEE
    }

    private var hpfPrevIn = 0f
    private var hpfPrevOut = 0f
    private var noiseFloorRms = INITIAL_NOISE_FLOOR_RMS
    private var scratch = FloatArray(2048)

    @Volatile
    var currentGain: Float = INITIAL_GAIN
        private set

    /**
     * Resets filter, noise-floor, and gain state (e.g. on AudioRecord hot-swap or new session).
     */
    fun reset() {
        hpfPrevIn = 0f
        hpfPrevOut = 0f
        noiseFloorRms = INITIAL_NOISE_FLOOR_RMS
        currentGain = INITIAL_GAIN
    }

    /**
     * Processes `samples[0 until count]` in-place and returns the raw (pre-DSP) peak amplitude.
     */
    fun processFrame(samples: ShortArray, count: Int): Int {
        if (count <= 0) return 0

        if (count > scratch.size) {
            scratch = FloatArray(count)
        }

        var rawPeak = 0
        var sumSq = 0.0
        var prevIn = hpfPrevIn
        var prevOut = hpfPrevOut

        // Stages 1 & 2: Raw peak measurement + 1st-order high-pass filter
        for (i in 0 until count) {
            val s = samples[i].toInt()
            val absRaw = abs(s)
            if (absRaw > rawPeak) {
                rawPeak = absRaw
            }
            val x = s.toFloat()
            val y = HPF_ALPHA * (prevOut + x - prevIn)
            prevIn = x
            prevOut = y
            scratch[i] = y
            sumSq += y.toDouble() * y.toDouble()
        }
        hpfPrevIn = prevIn
        hpfPrevOut = prevOut

        // Stage 3: Frame RMS & adaptive noise-floor gate
        val rms = sqrt(sumSq / count).toFloat()
        val updatedFloor = when {
            rms < noiseFloorRms -> noiseFloorRms + NOISE_ADAPT_DOWN * (rms - noiseFloorRms)
            rms < noiseFloorRms * NOISE_UP_GATE_RATIO ->
                noiseFloorRms + NOISE_ADAPT_UP * (rms - noiseFloorRms)
            else -> noiseFloorRms
        }
        noiseFloorRms = updatedFloor.coerceIn(MIN_NOISE_FLOOR_RMS, MAX_NOISE_FLOOR_RMS)

        val speechThreshold = maxOf(noiseFloorRms * SPEECH_GATE_RATIO, MIN_SPEECH_RMS)
        val isSpeech = rms > speechThreshold

        // Stage 4: Smooth attack/release AGC target
        val startGain = currentGain
        val desiredGain = if (isSpeech) {
            (TARGET_RMS / rms).coerceIn(MIN_GAIN, MAX_GAIN)
        } else {
            IDLE_GAIN
        }
        val coeff = if (desiredGain < startGain) ATTACK_COEFF else RELEASE_COEFF
        val endGain = startGain + coeff * (desiredGain - startGain)
        val gainStep = if (count > 1) (endGain - startGain) / count else 0f
        currentGain = endGain

        // Stages 4b & 5: Per-sample gain ramp + soft-knee tanh limiter
        var gain = startGain
        for (i in 0 until count) {
            val scaled = scratch[i] * gain
            gain += gainStep

            val absVal = abs(scaled)
            val limited = if (absVal > LIMITER_KNEE) {
                val compressed = LIMITER_KNEE +
                    LIMITER_HEADROOM * tanh(((absVal - LIMITER_KNEE) / LIMITER_HEADROOM).toDouble()).toFloat()
                if (scaled >= 0f) compressed else -compressed
            } else {
                scaled
            }

            samples[i] = limited.toInt().coerceIn(-32768, 32767).toShort()
        }

        return rawPeak
    }
}
