require "garnet-audio"
require "./media_session"

module KinoPlayer
  # `Garnet::Audio::SoundSource` streaming live stereo 48 kHz PCM from the active `MediaSession?`,
  # optionally processed through a `Kino::DSP::Chain` (10-band GraphicEQ + brickwall Limiter).
  class SessionAudioSource < Garnet::Audio::SoundSource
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

  # Main-thread audio output driver pumping `Garnet::Audio::Device` + `Mixer`
  # each frame (supports hot-swapping `MediaSession` when opening a new file).
  class AudioOutput
    @session : MediaSession?
    @device : Garnet::Audio::Device? = nil
    @mixer : Garnet::Audio::Mixer? = nil
    @source : SessionAudioSource? = nil
    @started : Bool = false

    def initialize(@session : MediaSession? = nil)
    end

    def session=(new_session : MediaSession?) : MediaSession?
      @session = new_session
      @source.try { |src| src.session = new_session }
      new_session
    end

    def start : Nil
      return if @started
      @started = true
      device = Garnet::Audio::Device.new(MediaSession::AUDIO_SAMPLE_RATE, capacity: 16_384)
      mixer = Garnet::Audio::Mixer.new(MediaSession::AUDIO_SAMPLE_RATE)
      source = SessionAudioSource.new(@session)
      mixer.play_source(source)
      device.pump(mixer, 8192)
      device.start
      @device = device
      @mixer = mixer
      @source = source
    rescue ex
      STDERR.puts "KinoPlayer::AudioOutput warning: #{ex.message}"
    end

    def pump : Nil
      start unless @started
      device = @device
      mixer = @mixer
      return unless device && mixer
      device.pump(mixer, 8192)
      Garnet::ReleaseQueue.drain_current
    rescue ex
      STDERR.puts "KinoPlayer::AudioOutput pump error: #{ex.message}"
    end

    def stop : Nil
      @source.try(&.close)
      @source = nil
      @device.try(&.close)
      @device = nil
      @mixer = nil
      @started = false
      Garnet::ReleaseQueue.drain_current
    rescue
    end
  end
end
