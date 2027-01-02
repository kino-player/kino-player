require "kino-device"
require "./media_session"

module KinoPlayer
  # Streaming stereo 48 kHz PCM source reading from the active `MediaSession?`,
  # processed through a `Kino::DSP::Chain` (10-band GraphicEQ + brickwall Limiter).
  class SessionAudioSource
    property session : MediaSession?
    getter dsp_chain : Kino::DSP::Chain
    getter eq : Kino::DSP::GraphicEQ
    getter limiter : Kino::DSP::Limiter
    @closed : Bool = false

    def initialize(@session : MediaSession? = nil)
      @eq = Kino::DSP::GraphicEQ.new
      @limiter = Kino::DSP::Limiter.new(ceiling_db: -0.3_f32)
      @dsp_chain = Kino::DSP::Chain.new
      @dsp_chain << @eq
      @dsp_chain << @limiter
    end

    def render(output : Slice(Float32), sample_rate : Int32) : Int32
      return 0 if @closed
      session = @session
      unless session
        output.fill(0.0_f32)
        return output.size // 2
      end

      total_frames = output.size // 2
      written = 0
      while written < total_frames
        slice = output[written * 2, (total_frames - written) * 2]
        got = session.read_audio_frames(slice)
        break if got <= 0
        written += got
      end
      if written < total_frames
        output[written * 2, (total_frames - written) * 2].fill(0.0_f32)
      end
      if written > 0
        @dsp_chain.process(output[0, written * 2], sample_rate, 2)
      end
      total_frames
    end

    def finished? : Bool
      @closed
    end

    def close : Nil
      @closed = true
    end
  end

  # Main-thread audio output driver pumping `Kino::Device::Device` directly
  # each frame (zero `garnet-audio` dependency; supports hot-swapping `MediaSession`).
  class AudioOutput
    @session : MediaSession?
    @device : Kino::Device::Device? = nil
    @source : SessionAudioSource? = nil
    @started : Bool = false

    def initialize(@session : MediaSession? = nil)
    end

    def session=(new_session : MediaSession?) : MediaSession?
      @session = new_session
      @source.try { |src| src.session = new_session }
      new_session
    end

    def eq : Kino::DSP::GraphicEQ?
      @source.try(&.eq)
    end

    def start : Nil
      return if @started
      @started = true
      device = Kino::Device::Device.new(MediaSession::AUDIO_SAMPLE_RATE, capacity: 16_384)
      source = SessionAudioSource.new(@session)
      device.pump(source, 8192)
      device.start
      @device = device
      @source = source
    rescue ex
      STDERR.puts "KinoPlayer::AudioOutput warning: #{ex.message}"
    end

    def pump : Nil
      start unless @started
      device = @device
      source = @source
      return unless device && source
      device.pump(source, 8192)
      Kino::Device::ReleaseQueue.drain_current
    rescue ex
      STDERR.puts "KinoPlayer::AudioOutput pump error: #{ex.message}"
    end

    def stop : Nil
      @source.try(&.close)
      @source = nil
      @device.try(&.close)
      @device = nil
      @started = false
      Kino::Device::ReleaseQueue.drain_current
    rescue
    end
  end
end
