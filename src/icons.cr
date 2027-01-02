require "garnet-vector"

module KinoPlayer
  # Crisp vector icons (24x24 viewBox) for `Garnet::UI::Icon` player controls.
  module Icons
    # Filled right-pointing play triangle.
    PLAY = Garnet::Vector::Path.build do |p|
      p.move_to(6_f32, 4_f32)
      p.line_to(20_f32, 12_f32)
      p.line_to(6_f32, 20_f32)
      p.close
    end

    # Twin rounded vertical pause bars.
    PAUSE = Garnet::Vector::Path.build do |p|
      p.round_rect(5_f32, 4_f32, 4.5_f32, 16_f32, 1.5_f32)
      p.round_rect(14.5_f32, 4_f32, 4.5_f32, 16_f32, 1.5_f32)
    end

    # Double left-pointing rewind triangles.
    REWIND = Garnet::Vector::Path.build do |p|
      p.move_to(11.5_f32, 5_f32)
      p.line_to(2_f32, 12_f32)
      p.line_to(11.5_f32, 19_f32)
      p.close
      p.move_to(22_f32, 5_f32)
      p.line_to(12.5_f32, 12_f32)
      p.line_to(22_f32, 19_f32)
      p.close
    end

    # Double right-pointing fast-forward triangles.
    FAST_FORWARD = Garnet::Vector::Path.build do |p|
      p.move_to(2_f32, 5_f32)
      p.line_to(11.5_f32, 12_f32)
      p.line_to(2_f32, 19_f32)
      p.close
      p.move_to(12.5_f32, 5_f32)
      p.line_to(22_f32, 12_f32)
      p.line_to(12.5_f32, 19_f32)
      p.close
    end

    # Speaker cone with two sound bars.
    VOLUME = Garnet::Vector::Path.build do |p|
      p.move_to(3_f32, 9_f32)
      p.line_to(7.5_f32, 9_f32)
      p.line_to(13_f32, 4.5_f32)
      p.line_to(13_f32, 19.5_f32)
      p.line_to(7.5_f32, 15_f32)
      p.line_to(3_f32, 15_f32)
      p.close
      p.round_rect(15.5_f32, 8.5_f32, 2.2_f32, 7_f32, 1.1_f32)
      p.round_rect(19.2_f32, 5.5_f32, 2.2_f32, 13_f32, 1.1_f32)
    end

    # Speaker cone with X mute cross.
    VOLUME_MUTED = Garnet::Vector::Path.build do |p|
      p.move_to(3_f32, 9_f32)
      p.line_to(7.5_f32, 9_f32)
      p.line_to(13_f32, 4.5_f32)
      p.line_to(13_f32, 19.5_f32)
      p.line_to(7.5_f32, 15_f32)
      p.line_to(3_f32, 15_f32)
      p.close
      # Diagonal X
      p.move_to(15.5_f32, 8.5_f32)
      p.line_to(17_f32, 7_f32)
      p.line_to(22_f32, 12_f32)
      p.line_to(20.5_f32, 13.5_f32)
      p.close
      p.move_to(20.5_f32, 7_f32)
      p.line_to(22_f32, 8.5_f32)
      p.line_to(17_f32, 13.5_f32)
      p.line_to(15.5_f32, 12_f32)
      p.close
    end

    # Audio track selector: beamed double musical note.
    AUDIO_TRACK = Garnet::Vector::Path.build do |p|
      # Left & right note stems + top beam
      p.move_to(8.5_f32, 5_f32)
      p.line_to(20_f32, 3_f32)
      p.line_to(20_f32, 16_f32)
      p.line_to(17.8_f32, 16_f32)
      p.line_to(17.8_f32, 6.2_f32)
      p.line_to(10.7_f32, 7.4_f32)
      p.line_to(10.7_f32, 18_f32)
      p.line_to(8.5_f32, 18_f32)
      p.close
      # Note heads
      p.circle(7.2_f32, 18_f32, 3.2_f32)
      p.circle(16.5_f32, 16_f32, 3.2_f32)
    end

    # Subtitle / Closed Captions icon: speech/caption box with horizontal text lines.
    SUBTITLES = Garnet::Vector::Path.build do |p|
      # Top & bottom frame bars + side frame bars (hollow rounded box)
      p.round_rect(2_f32, 4.5_f32, 20_f32, 2.2_f32, 1_f32)
      p.round_rect(2_f32, 17.3_f32, 20_f32, 2.2_f32, 1_f32)
      p.round_rect(2_f32, 4.5_f32, 2.2_f32, 15_f32, 1_f32)
      p.round_rect(19.8_f32, 4.5_f32, 2.2_f32, 15_f32, 1_f32)
      # Two caption text lines inside
      p.round_rect(5.8_f32, 10.2_f32, 6.5_f32, 2.1_f32, 1_f32)
      p.round_rect(13.8_f32, 10.2_f32, 4.4_f32, 2.1_f32, 1_f32)
      p.round_rect(5.8_f32, 13.7_f32, 4.2_f32, 2.1_f32, 1_f32)
      p.round_rect(11.4_f32, 13.7_f32, 6.8_f32, 2.1_f32, 1_f32)
    end

    # Playlist icon: three horizontal bars with a small play indicator.
    PLAYLIST = Garnet::Vector::Path.build do |p|
      p.round_rect(3_f32, 5_f32, 18_f32, 2.4_f32, 1.2_f32)
      p.round_rect(3_f32, 10.8_f32, 13_f32, 2.4_f32, 1.2_f32)
      p.round_rect(3_f32, 16.6_f32, 10_f32, 2.4_f32, 1.2_f32)
      # Mini play triangle at bottom-right
      p.move_to(15.5_f32, 13.5_f32)
      p.line_to(21.5_f32, 17_f32)
      p.line_to(15.5_f32, 20.5_f32)
      p.close
    end

    # Shuffle icon: two crossing arrows.
    SHUFFLE = Garnet::Vector::Path.build do |p|
      # Diagonal 1 (bottom-left to top-right)
      p.move_to(3_f32, 16.2_f32)
      p.line_to(7.5_f32, 16.2_f32)
      p.line_to(15.5_f32, 6.2_f32)
      p.line_to(18.5_f32, 6.2_f32)
      p.line_to(18.5_f32, 8.4_f32)
      p.line_to(16.5_f32, 8.4_f32)
      p.line_to(8.5_f32, 18.4_f32)
      p.line_to(3_f32, 18.4_f32)
      p.close
      # Top-right arrowhead
      p.move_to(17.5_f32, 4_f32)
      p.line_to(21.5_f32, 7.3_f32)
      p.line_to(17.5_f32, 10.6_f32)
      p.close
      # Diagonal 2 (top-left to bottom-right)
      p.move_to(3_f32, 6.2_f32)
      p.line_to(8.5_f32, 6.2_f32)
      p.line_to(16.5_f32, 16.2_f32)
      p.line_to(18.5_f32, 16.2_f32)
      p.line_to(18.5_f32, 18.4_f32)
      p.line_to(15.5_f32, 18.4_f32)
      p.line_to(7.5_f32, 8.4_f32)
      p.line_to(3_f32, 8.4_f32)
      p.close
      # Bottom-right arrowhead
      p.move_to(17.5_f32, 14_f32)
      p.line_to(21.5_f32, 17.3_f32)
      p.line_to(17.5_f32, 20.6_f32)
      p.close
    end

    # Repeat (None / All) icon: top & bottom loop arrows.
    REPEAT = Garnet::Vector::Path.build do |p|
      # Top bar going right
      p.round_rect(4_f32, 6_f32, 13.5_f32, 2.3_f32, 1_f32)
      p.round_rect(4_f32, 6_f32, 2.3_f32, 5.5_f32, 1_f32)
      # Top-right arrowhead
      p.move_to(16.5_f32, 3.6_f32)
      p.line_to(21_f32, 7.15_f32)
      p.line_to(16.5_f32, 10.7_f32)
      p.close
      # Bottom bar going left
      p.round_rect(6.5_f32, 15.7_f32, 13.5_f32, 2.3_f32, 1_f32)
      p.round_rect(17.7_f32, 12.5_f32, 2.3_f32, 5.5_f32, 1_f32)
      # Bottom-left arrowhead
      p.move_to(7.5_f32, 13.3_f32)
      p.line_to(3_f32, 16.85_f32)
      p.line_to(7.5_f32, 20.4_f32)
      p.close
    end

    # Repeat One icon: loop arrows with a bold "1" in the center.
    REPEAT_ONE = Garnet::Vector::Path.build do |p|
      p.round_rect(4_f32, 5.5_f32, 13.5_f32, 2.1_f32, 1_f32)
      p.round_rect(4_f32, 5.5_f32, 2.1_f32, 5_f32, 1_f32)
      p.move_to(16.5_f32, 3.3_f32)
      p.line_to(21_f32, 6.55_f32)
      p.line_to(16.5_f32, 9.8_f32)
      p.close
      p.round_rect(6.5_f32, 16.4_f32, 13.5_f32, 2.1_f32, 1_f32)
      p.round_rect(17.9_f32, 13.5_f32, 2.1_f32, 5_f32, 1_f32)
      p.move_to(7.5_f32, 14.2_f32)
      p.line_to(3_f32, 17.45_f32)
      p.line_to(7.5_f32, 20.7_f32)
      p.close
      # Center "1"
      p.round_rect(11.1_f32, 9.2_f32, 2.0_f32, 5.8_f32, 0.7_f32)
      p.move_to(9.5_f32, 10.7_f32)
      p.line_to(11.5_f32, 9.2_f32)
      p.line_to(11.5_f32, 10.9_f32)
      p.close
    end

    # Previous track icon: vertical bar + left triangle.
    PREV_TRACK = Garnet::Vector::Path.build do |p|
      p.round_rect(4.5_f32, 5_f32, 2.8_f32, 14_f32, 1_f32)
      p.move_to(19.5_f32, 5_f32)
      p.line_to(8.5_f32, 12_f32)
      p.line_to(19.5_f32, 19_f32)
      p.close
    end

    # Next track icon: right triangle + vertical bar.
    NEXT_TRACK = Garnet::Vector::Path.build do |p|
      p.move_to(4.5_f32, 5_f32)
      p.line_to(15.5_f32, 12_f32)
      p.line_to(4.5_f32, 19_f32)
      p.close
      p.round_rect(16.7_f32, 5_f32, 2.8_f32, 14_f32, 1_f32)
    end

    # Equalizer icon: three vertical fader tracks with knobs.
    EQUALIZER = Garnet::Vector::Path.build do |p|
      # Left fader
      p.round_rect(4.5_f32, 4_f32, 2.2_f32, 16_f32, 1.1_f32)
      p.round_rect(3_f32, 7_f32, 5.2_f32, 3_f32, 1.2_f32)
      # Middle fader
      p.round_rect(10.9_f32, 4_f32, 2.2_f32, 16_f32, 1.1_f32)
      p.round_rect(9.4_f32, 13.5_f32, 5.2_f32, 3_f32, 1.2_f32)
      # Right fader
      p.round_rect(17.3_f32, 4_f32, 2.2_f32, 16_f32, 1.1_f32)
      p.round_rect(15.8_f32, 9.5_f32, 5.2_f32, 3_f32, 1.2_f32)
    end
  end
end
