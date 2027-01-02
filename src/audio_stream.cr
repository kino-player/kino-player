require "kino-device"
require "./media_session"

module KinoPlayer
  # Streaming stereo 48 kHz PCM source reading from the active `MediaSession?`,
  # with gapless next-track handoff, optional equal-power crossfading, and
  # a `Kino::DSP::Chain` (ReplayGain -> 10-band GraphicEQ -> brickwall Limiter).
  class SessionAudioSource
    property session : MediaSession?
    getter dsp_chain : Kino::DSP::Chain
    getter replay_gain : Kino::DSP::ReplayGain
    getter eq : Kino::DSP::GraphicEQ
    getter limiter : Kino::DSP::Limiter
    property? gapless : Bool = true
    property crossfade_seconds : Float64 = 0.0

    @next_session : MediaSession? = nil
    @promoted_session : MediaSession? = nil
    @crossfading : Bool = false
    @crossfade_pos : Int64 = 0_i64
    @crossfade_total : Int64 = 0_i64
    @fade_buf : Slice(Float32) = Slice(Float32).new(16_384, 0.0_f32)
    @mutex = Mutex.new
    @closed : Bool = false

    def initialize(@session : MediaSession? = nil)
      @replay_gain = Kino::DSP::ReplayGain.new(Kino::DSP::ReplayGain::Mode::Off)
      @eq = Kino::DSP::GraphicEQ.new
      @limiter = Kino::DSP::Limiter.new(ceiling_db: -0.3_f32)
      @dsp_chain = Kino::DSP::Chain.new
      @dsp_chain << @replay_gain
      @dsp_chain << @eq
      @dsp_chain << @limiter
    end

    def set_session(new_session : MediaSession?) : Nil
      @mutex.synchronize do
        @session = new_session
        @next_session = nil
        @promoted_session = nil
        @crossfading = false
        @crossfade_pos = 0_i64
        @crossfade_total = 0_i64
        apply_replay_gain_locked(new_session.try(&.replay_gain))
      end
    end

    def queue_next(next_session : MediaSession?) : Nil
      @mutex.synchronize do
        @next_session = next_session
        @crossfading = false
        @crossfade_pos = 0_i64
        @crossfade_total = 0_i64
      end
    end

    def has_queued_next? : Bool
      @mutex.synchronize { !@next_session.nil? }
    end

    # Returns the newly active session if a gapless or crossfade handoff completed on the audio pump.
    def take_promoted_session : MediaSession?
      @mutex.synchronize do
        s = @promoted_session
        @promoted_session = nil
        s
      end
    end

    def apply_replay_gain(rg : Kino::Metadata::ReplayGain?) : Nil
      @mutex.synchronize { apply_replay_gain_locked(rg) }
    end

    private def apply_replay_gain_locked(rg : Kino::Metadata::ReplayGain?) : Nil
      if rg && !rg.empty?
        @replay_gain.track_gain_db = rg.track_gain_db
        @replay_gain.track_peak = rg.track_peak
        @replay_gain.album_gain_db = rg.album_gain_db
        @replay_gain.album_peak = rg.album_peak
      else
        @replay_gain.track_gain_db = nil
        @replay_gain.track_peak = nil
        @replay_gain.album_gain_db = nil
        @replay_gain.album_peak = nil
      end
    end

    def render(output : Slice(Float32), sample_rate : Int32) : Int32
      return 0 if @closed
      total_frames = output.size // 2
      return 0 if total_frames <= 0

      written = @mutex.synchronize do
        render_locked(output, total_frames, sample_rate)
      end

      if written < total_frames
        output[written * 2, (total_frames - written) * 2].fill(0.0_f32)
      end
      if written > 0
        @dsp_chain.process(output[0, written * 2], sample_rate, 2)
      end
      total_frames
    end

    private def render_locked(output : Slice(Float32), total_frames : Int32, sample_rate : Int32) : Int32
      session = @session
      unless session
        return 0
      end

      # Check if we should begin crossfading into the pre-queued next session
      if !@crossfading && @crossfade_seconds > 0.0 && (nxt = @next_session) && session.playing?
        dur = session.duration
        if dur > @crossfade_seconds && (dur - session.current_time) <= @crossfade_seconds
          @crossfading = true
          @crossfade_pos = 0_i64
          @crossfade_total = (@crossfade_seconds * sample_rate.to_f64).round.to_i64.clamp(1_i64, Int64::MAX)
          nxt.play unless nxt.playing?
        end
      end

      if @crossfading && (nxt = @next_session)
        return render_crossfade_locked(session, nxt, output, total_frames)
      end

      written = 0
      while written < total_frames
        slice = output[written * 2, (total_frames - written) * 2]
        got = session.read_audio_frames(slice)
        if got <= 0
          # Sample-exact gapless handoff when next session is pre-queued
          if @gapless && (nxt = @next_session)
            @next_session = nil
            @session = nxt
            @promoted_session = nxt
            nxt.play unless nxt.playing?
            apply_replay_gain_locked(nxt.replay_gain)
            session = nxt
            next
          end
          break
        end
        written += got
      end
      written
    end

    private def render_crossfade_locked(
      cur : MediaSession,
      nxt : MediaSession,
      output : Slice(Float32),
      total_frames : Int32,
    ) : Int32
      needed_samples = total_frames * 2
      @fade_buf = Slice(Float32).new(needed_samples, 0.0_f32) if @fade_buf.size < needed_samples
      nxt_slice = @fade_buf[0, needed_samples]

      cur_read = 0
      while cur_read < total_frames
        got = cur.read_audio_frames(output[cur_read * 2, (total_frames - cur_read) * 2])
        break if got <= 0
        cur_read += got
      end
      output[cur_read * 2, (total_frames - cur_read) * 2].fill(0.0_f32) if cur_read < total_frames

      nxt_read = 0
      while nxt_read < total_frames
        got = nxt.read_audio_frames(nxt_slice[nxt_read * 2, (total_frames - nxt_read) * 2])
        break if got <= 0
        nxt_read += got
      end
      nxt_slice[nxt_read * 2, (total_frames - nxt_read) * 2].fill(0.0_f32) if nxt_read < total_frames

      frames = {cur_read, nxt_read}.max
      half_pi = (Math::PI * 0.5).to_f64
      frames.times do |f|
        t = ((@crossfade_pos + f).to_f64 / @crossfade_total.to_f64).clamp(0.0, 1.0)
        g_out = Math.cos(t * half_pi).to_f32
        g_in = Math.sin(t * half_pi).to_f32
        idx = f * 2
        output[idx] = output[idx] * g_out + nxt_slice[idx] * g_in
        output[idx + 1] = output[idx + 1] * g_out + nxt_slice[idx + 1] * g_in
      end
      @crossfade_pos += frames

      if @crossfade_pos >= @crossfade_total || cur_read == 0
        @crossfading = false
        @next_session = nil
        @session = nxt
        @promoted_session = nxt
        apply_replay_gain_locked(nxt.replay_gain)
      end
      frames
    end

    def finished? : Bool
      @closed
    end

    def close : Nil
      @closed = true
    end
  end

  # Main-thread audio output driver pumping `Kino::Device::Device` directly
  # each frame (zero `garnet-audio` dependency; supports hot-swapping `MediaSession`,
  # gapless pre-queuing, equal-power crossfades, ReplayGain, and 10-band EQ).
  class AudioOutput
    @session : MediaSession?
    @device : Kino::Device::Device? = nil
    @source : SessionAudioSource
    @started : Bool = false

    def initialize(@session : MediaSession? = nil)
      @source = SessionAudioSource.new(@session)
    end

    def session=(new_session : MediaSession?) : MediaSession?
      @session = new_session
      @source.set_session(new_session)
      new_session
    end

    def eq : Kino::DSP::GraphicEQ
      @source.eq
    end

    def replay_gain : Kino::DSP::ReplayGain
      @source.replay_gain
    end

    def gapless? : Bool
      @source.gapless?
    end

    def gapless=(value : Bool) : Bool
      @source.gapless = value
    end

    def crossfade_seconds : Float64
      @source.crossfade_seconds
    end

    def crossfade_seconds=(value : Float64) : Float64
      @source.crossfade_seconds = value.clamp(0.0, 12.0)
    end

    def queue_next(next_session : MediaSession?) : Nil
      @source.queue_next(next_session)
    end

    def has_queued_next? : Bool
      @source.has_queued_next?
    end

    def take_promoted_session : MediaSession?
      @source.take_promoted_session
    end

    def start : Nil
      return if @started
      @started = true
      device = Kino::Device::Device.new(MediaSession::AUDIO_SAMPLE_RATE, capacity: 16_384)
      device.pump(@source, 8192)
      device.start
      @device = device
    rescue ex
      STDERR.puts "KinoPlayer::AudioOutput warning: #{ex.message}"
    end

    def pump : Nil
      start unless @started
      device = @device
      return unless device
      device.pump(@source, 8192)
      Kino::Device::ReleaseQueue.drain_current
    rescue ex
      STDERR.puts "KinoPlayer::AudioOutput pump error: #{ex.message}"
    end

    def stop : Nil
      @source.close
      @device.try(&.close)
      @device = nil
      @started = false
      Kino::Device::ReleaseQueue.drain_current
    rescue
    end
  end
end
