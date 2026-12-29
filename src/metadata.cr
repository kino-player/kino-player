module KinoPlayer
  record TrackMetadata,
    title : String = "",
    artist : String = "",
    album : String = "",
    duration : Float64 = -1.0 do
    def artist_album : String
      if !@artist.empty? && !@album.empty?
        "#{@artist} — #{@album}"
      elsif !@artist.empty?
        @artist
      elsif !@album.empty?
        @album
      else
        ""
      end
    end
  end

  # Lightweight pure-Crystal audio/container tag reader extracting title, artist,
  # and album from ID3v2/ID3v1 (MP3), FLAC, Ogg Vorbis/Opus, and MP4/M4A/MOV files.
  module MetadataReader
    def self.read(path : String) : TrackMetadata
      return TrackMetadata.new unless File.file?(path)

      File.open(path, "rb") do |io|
        header = Bytes.new(12)
        n = io.read(header)
        return TrackMetadata.new if n < 4

        if header[0] == 'I'.ord && header[1] == 'D'.ord && header[2] == '3'.ord
          meta = parse_id3v2(io, header)
          return meta if !meta.title.empty? || !meta.artist.empty? || !meta.album.empty?
          return parse_id3v1(io)
        elsif header[0] == 'f'.ord && header[1] == 'L'.ord && header[2] == 'a'.ord && header[3] == 'C'.ord
          return parse_flac(io)
        elsif header[0] == 'O'.ord && header[1] == 'g'.ord && header[2] == 'g'.ord && header[3] == 'S'.ord
          return parse_ogg(io)
        elsif n >= 8 && header[4] == 'f'.ord && header[5] == 't'.ord && header[6] == 'y'.ord && header[7] == 'p'.ord
          return parse_mp4(io)
        else
          # Try ID3v1 trailer for untagged MP3s
          ext = File.extname(path).downcase
          return parse_id3v1(io) if ext == ".mp3"
        end
      end
      TrackMetadata.new
    rescue
      TrackMetadata.new
    end

    private def self.parse_id3v2(io : File, header : Bytes) : TrackMetadata
      return TrackMetadata.new if header.size < 10
      ver_major = header[3]
      tag_size = ((header[6].to_i & 0x7F) << 21) |
                 ((header[7].to_i & 0x7F) << 14) |
                 ((header[8].to_i & 0x7F) << 7) |
                 (header[9].to_i & 0x7F)
      return TrackMetadata.new if tag_size <= 0 || tag_size > 8_000_000

      io.pos = 10
      data = Bytes.new(tag_size)
      read_n = io.read_fully?(data) ? tag_size : 0
      return TrackMetadata.new if read_n == 0

      title = ""
      artist = ""
      album = ""
      pos = 0

      # Skip extended header if flag bit 6 is set (ID3v2.3 / v2.4)
      if (header[5] & 0x40) != 0 && ver_major >= 3 && pos + 4 <= data.size
        ext_size = if ver_major == 4
                     ((data[pos].to_i & 0x7F) << 21) | ((data[pos + 1].to_i & 0x7F) << 14) |
                       ((data[pos + 2].to_i & 0x7F) << 7) | (data[pos + 3].to_i & 0x7F)
                   else
                     IO::ByteFormat::BigEndian.decode(UInt32, data[pos, 4]).to_i + 4
                   end
        pos += ext_size if ext_size > 0
      end

      if ver_major == 2
        while pos + 6 <= data.size
          break if data[pos] == 0
          fid = String.new(data[pos, 3])
          fsize = (data[pos + 3].to_i << 16) | (data[pos + 4].to_i << 8) | data[pos + 5].to_i
          pos += 6
          break if fsize <= 0 || pos + fsize > data.size
          payload = data[pos, fsize]
          pos += fsize
          case fid
          when "TT2" then title = decode_id3_text(payload)
          when "TP1" then artist = decode_id3_text(payload)
          when "TAL" then album = decode_id3_text(payload)
          end
        end
      else
        while pos + 10 <= data.size
          break if data[pos] == 0
          fid = String.new(data[pos, 4])
          fsize = if ver_major == 4
                    ((data[pos + 4].to_i & 0x7F) << 21) | ((data[pos + 5].to_i & 0x7F) << 14) |
                      ((data[pos + 6].to_i & 0x7F) << 7) | (data[pos + 7].to_i & 0x7F)
                  else
                    IO::ByteFormat::BigEndian.decode(UInt32, data[pos + 4, 4]).to_i
                  end
          pos += 10
          break if fsize <= 0 || pos + fsize > data.size
          payload = data[pos, fsize]
          pos += fsize
          case fid
          when "TIT2" then title = decode_id3_text(payload)
          when "TPE1" then artist = decode_id3_text(payload)
          when "TALB" then album = decode_id3_text(payload)
          end
        end
      end

      TrackMetadata.new(title: title, artist: artist, album: album)
    end

    private def self.decode_id3_text(payload : Bytes) : String
      return "" if payload.empty?
      encoding = payload[0]
      raw = payload[1..]
      return "" if raw.empty?

      str = case encoding
            when 0 # ISO-8859-1
              String.build do |io|
                raw.each do |b|
                  break if b == 0
                  io << b.chr
                end
              end
            when 1 # UTF-16 with BOM
              decode_utf16(raw)
            when 2 # UTF-16BE without BOM
              decode_utf16_bytes(raw, big_endian: true)
            when 3 # UTF-8
              trim_len = raw.index(0_u8) || raw.size
              String.new(raw[0, trim_len])
            else
              trim_len = raw.index(0_u8) || raw.size
              String.new(raw[0, trim_len])
            end
      str.strip
    rescue
      ""
    end

    private def self.decode_utf16(raw : Bytes) : String
      return "" if raw.size < 2
      if raw[0] == 0xFF && raw[1] == 0xFE
        decode_utf16_bytes(raw[2..], big_endian: false)
      elsif raw[0] == 0xFE && raw[1] == 0xFF
        decode_utf16_bytes(raw[2..], big_endian: true)
      else
        decode_utf16_bytes(raw, big_endian: false)
      end
    end

    private def self.decode_utf16_bytes(raw : Bytes, *, big_endian : Bool) : String
      units = Slice(UInt16).new(raw.size // 2)
      count = 0
      i = 0
      while i + 1 < raw.size
        u = big_endian ? ((raw[i].to_u16 << 8) | raw[i + 1].to_u16) : (raw[i].to_u16 | (raw[i + 1].to_u16 << 8))
        break if u == 0_u16
        units[count] = u
        count += 1
        i += 2
      end
      String.from_utf16(units[0, count])
    rescue
      ""
    end

    private def self.parse_id3v1(io : File) : TrackMetadata
      size = io.size
      return TrackMetadata.new if size < 128
      io.pos = size - 128
      buf = Bytes.new(128)
      return TrackMetadata.new unless io.read_fully?(buf)
      return TrackMetadata.new unless buf[0] == 'T'.ord && buf[1] == 'A'.ord && buf[2] == 'G'.ord

      clean = ->(slice : Bytes) do
        len = slice.index(0_u8) || slice.size
        String.build { |s| slice[0, len].each { |b| s << b.chr } }.strip
      end
      TrackMetadata.new(
        title: clean.call(buf[3, 30]),
        artist: clean.call(buf[33, 30]),
        album: clean.call(buf[63, 30]),
      )
    end

    private def self.parse_flac(io : File) : TrackMetadata
      io.pos = 4
      title = ""
      artist = ""
      album = ""
      duration = -1.0
      hdr = Bytes.new(4)

      loop do
        break unless io.read_fully?(hdr)
        is_last = (hdr[0] & 0x80) != 0
        block_type = hdr[0] & 0x7F
        block_len = (hdr[1].to_i << 16) | (hdr[2].to_i << 8) | hdr[3].to_i

        if block_type == 0 && block_len >= 18 # STREAMINFO
          si = Bytes.new(block_len)
          break unless io.read_fully?(si)
          sr = (si[10].to_u32 << 12) | (si[11].to_u32 << 4) | (si[12].to_u32 >> 4)
          total_samples = ((si[13].to_u64 & 0x0F) << 32) |
                          (si[14].to_u64 << 24) | (si[15].to_u64 << 16) |
                          (si[16].to_u64 << 8) | si[17].to_u64
          duration = total_samples.to_f64 / sr.to_f64 if sr > 0 && total_samples > 0
        elsif block_type == 4 && block_len > 8 && block_len < 2_000_000 # VORBIS_COMMENT
          vc = Bytes.new(block_len)
          break unless io.read_fully?(vc)
          t, a, al = parse_vorbis_comments(vc)
          title = t unless t.empty?
          artist = a unless a.empty?
          album = al unless al.empty?
        else
          io.seek(block_len, IO::Seek::Current)
        end
        break if is_last
      end

      TrackMetadata.new(title: title, artist: artist, album: album, duration: duration)
    end

    private def self.parse_ogg(io : File) : TrackMetadata
      io.pos = 0
      buf = Bytes.new(65_536)
      n = io.read(buf)
      return TrackMetadata.new if n < 32
      slice = buf[0, n]

      # Look for OpusTags or \x03vorbis marker
      offset = find_bytes(slice, "OpusTags".to_slice)
      if offset
        offset += 8
      elsif v_off = find_bytes(slice, Bytes[3_u8, 'v'.ord.to_u8, 'o'.ord.to_u8, 'r'.ord.to_u8, 'b'.ord.to_u8, 'i'.ord.to_u8, 's'.ord.to_u8])
        offset = v_off + 7
      end
      return TrackMetadata.new unless offset && offset < slice.size

      t, a, al = parse_vorbis_comments(slice[offset..])
      TrackMetadata.new(title: t, artist: a, album: al)
    end

    private def self.parse_vorbis_comments(data : Bytes) : {String, String, String}
      return {"", "", ""} if data.size < 8
      pos = 0
      vendor_len = IO::ByteFormat::LittleEndian.decode(UInt32, data[pos, 4]).to_i
      pos += 4 + vendor_len
      return {"", "", ""} if pos + 4 > data.size

      count = IO::ByteFormat::LittleEndian.decode(UInt32, data[pos, 4]).to_i
      pos += 4
      title = ""
      artist = ""
      album = ""

      count.clamp(0, 256).times do
        break if pos + 4 > data.size
        len = IO::ByteFormat::LittleEndian.decode(UInt32, data[pos, 4]).to_i
        pos += 4
        break if len < 0 || pos + len > data.size
        entry = String.new(data[pos, len])
        pos += len
        if eq = entry.index('=')
          key = entry[0...eq].upcase
          val = entry[(eq + 1)..].strip
          case key
          when "TITLE"       then title = val if title.empty?
          when "ARTIST"      then artist = val if artist.empty?
          when "ALBUMARTIST" then artist = val if artist.empty?
          when "ALBUM"       then album = val if album.empty?
          end
        end
      end
      {title, artist, album}
    end

    private def self.parse_mp4(io : File) : TrackMetadata
      file_size = io.size.to_i64
      io.pos = 0
      title = ""
      artist = ""
      album = ""

      find_mp4_ilst(io, 0_i64, file_size) do |atom_name, value|
        case atom_name
        when "\u00A9nam" then title = value if title.empty?
        when "\u00A9ART" then artist = value if artist.empty?
        when "aART"      then artist = value if artist.empty?
        when "\u00A9alb" then album = value if album.empty?
        end
      end

      TrackMetadata.new(title: title, artist: artist, album: album)
    end

    private def self.find_mp4_ilst(io : File, start_pos : Int64, end_pos : Int64, &block : String, String ->) : Nil
      pos = start_pos
      hdr = Bytes.new(8)
      while pos + 8 <= end_pos
        io.pos = pos
        break unless io.read_fully?(hdr)
        size = IO::ByteFormat::BigEndian.decode(UInt32, hdr[0, 4]).to_i64
        type = String.new(hdr[4, 4])
        hdr_len = 8_i64
        if size == 1
          ext = Bytes.new(8)
          break unless io.read_fully?(ext)
          size = IO::ByteFormat::BigEndian.decode(UInt64, ext).to_i64
          hdr_len = 16_i64
        elsif size == 0
          size = end_pos - pos
        end
        break if size < hdr_len || pos + size > end_pos

        body_start = pos + hdr_len
        body_end = pos + size

        case type
        when "moov", "udta"
          find_mp4_ilst(io, body_start, body_end, &block)
        when "meta"
          # FullBox: 4 bytes version/flags before children
          find_mp4_ilst(io, body_start + 4, body_end, &block) if body_start + 4 < body_end
        when "ilst"
          parse_mp4_ilst_children(io, body_start, body_end, &block)
        end

        pos += size
      end
    end

    private def self.parse_mp4_ilst_children(io : File, start_pos : Int64, end_pos : Int64, &block : String, String ->) : Nil
      pos = start_pos
      hdr = Bytes.new(8)
      while pos + 8 <= end_pos
        io.pos = pos
        break unless io.read_fully?(hdr)
        size = IO::ByteFormat::BigEndian.decode(UInt32, hdr[0, 4]).to_i64
        # Preserve raw byte-for-byte 4-char tag name (including 0xA9 copyright symbol)
        tag = String.build { |s| 4.times { |i| s << hdr[4 + i].chr } }
        break if size < 8 || pos + size > end_pos

        # Look for child `data` box inside this ilst item
        sub_pos = pos + 8
        sub_end = pos + size
        while sub_pos + 16 <= sub_end
          io.pos = sub_pos
          break unless io.read_fully?(hdr)
          sub_size = IO::ByteFormat::BigEndian.decode(UInt32, hdr[0, 4]).to_i64
          sub_type = String.new(hdr[4, 4])
          break if sub_size < 16 || sub_pos + sub_size > sub_end
          if sub_type == "data"
            # 8 bytes type+locale after header
            text_len = (sub_size - 16).to_i
            if text_len > 0 && text_len < 4096
              io.pos = sub_pos + 16
              tbuf = Bytes.new(text_len)
              if io.read_fully?(tbuf)
                val = String.new(tbuf).strip
                yield tag, val unless val.empty?
              end
            end
            break
          end
          sub_pos += sub_size
        end

        pos += size
      end
    end

    private def self.find_bytes(haystack : Bytes, needle : Bytes) : Int32?
      return nil if needle.empty? || needle.size > haystack.size
      limit = haystack.size - needle.size
      0.upto(limit) do |i|
        match = true
        needle.size.times do |j|
          if haystack[i + j] != needle[j]
            match = false
            break
          end
        end
        return i if match
      end
      nil
    end

    COVER_FILENAMES = ["cover.jpg", "cover.jpeg", "cover.png", "folder.jpg", "front.jpg", "album.jpg", "artwork.jpg", "artwork.png"]

    # Extracts raw encoded cover art bytes (JPEG/PNG/etc.) from ID3v2 `APIC`/`PIC`,
    # MP4/M4A `covr`, FLAC `PICTURE`, or a sibling folder image file.
    def self.read_cover_art(path : String) : Bytes?
      return nil unless File.file?(path)

      embedded = File.open(path, "rb") do |io|
        header = Bytes.new(12)
        n = io.read(header)
        next nil if n < 4

        if header[0] == 'I'.ord && header[1] == 'D'.ord && header[2] == '3'.ord
          extract_id3v2_cover(io, header)
        elsif header[0] == 'f'.ord && header[1] == 'L'.ord && header[2] == 'a'.ord && header[3] == 'C'.ord
          extract_flac_cover(io)
        elsif n >= 8 && header[4] == 'f'.ord && header[5] == 't'.ord && header[6] == 'y'.ord && header[7] == 'p'.ord
          extract_mp4_cover(io)
        else
          nil
        end
      end
      return embedded if embedded && !embedded.empty?

      dir = File.dirname(path)
      COVER_FILENAMES.each do |fname|
        candidate = File.join(dir, fname)
        if File.file?(candidate) && File.size(candidate) < 8_000_000
          return File.read(candidate).to_slice
        end
      end
      nil
    rescue
      nil
    end

    private def self.extract_id3v2_cover(io : File, header : Bytes) : Bytes?
      return nil if header.size < 10
      ver_major = header[3]
      tag_size = ((header[6].to_i & 0x7F) << 21) |
                 ((header[7].to_i & 0x7F) << 14) |
                 ((header[8].to_i & 0x7F) << 7) |
                 (header[9].to_i & 0x7F)
      return nil if tag_size <= 0 || tag_size > 16_000_000

      io.pos = 10
      data = Bytes.new(tag_size)
      return nil unless io.read_fully?(data)

      pos = 0
      if (header[5] & 0x40) != 0 && ver_major >= 3 && pos + 4 <= data.size
        ext_size = if ver_major == 4
                     ((data[pos].to_i & 0x7F) << 21) | ((data[pos + 1].to_i & 0x7F) << 14) |
                       ((data[pos + 2].to_i & 0x7F) << 7) | (data[pos + 3].to_i & 0x7F)
                   else
                     IO::ByteFormat::BigEndian.decode(UInt32, data[pos, 4]).to_i + 4
                   end
        pos += ext_size if ext_size > 0
      end

      if ver_major == 2
        while pos + 6 <= data.size
          break if data[pos] == 0
          fid = String.new(data[pos, 3])
          fsize = (data[pos + 3].to_i << 16) | (data[pos + 4].to_i << 8) | data[pos + 5].to_i
          pos += 6
          break if fsize <= 0 || pos + fsize > data.size
          if fid == "PIC" && fsize > 6
            payload = data[pos, fsize]
            enc = payload[0]
            # 1 byte encoding + 3 bytes format + 1 byte pic_type + null-terminated desc
            desc_start = 5
            img_off = skip_id3_string(payload, desc_start, enc)
            return payload[img_off..].dup if img_off < payload.size
          end
          pos += fsize
        end
      else
        while pos + 10 <= data.size
          break if data[pos] == 0
          fid = String.new(data[pos, 4])
          fsize = if ver_major == 4
                    ((data[pos + 4].to_i & 0x7F) << 21) | ((data[pos + 5].to_i & 0x7F) << 14) |
                      ((data[pos + 6].to_i & 0x7F) << 7) | (data[pos + 7].to_i & 0x7F)
                  else
                    IO::ByteFormat::BigEndian.decode(UInt32, data[pos + 4, 4]).to_i
                  end
          pos += 10
          break if fsize <= 0 || pos + fsize > data.size
          if fid == "APIC" && fsize > 6
            payload = data[pos, fsize]
            enc = payload[0]
            mime_end = payload[1..].index(0_u8)
            if mime_end
              desc_start = 1 + mime_end + 1 + 1 # +null +pic_type
              img_off = skip_id3_string(payload, desc_start, enc)
              return payload[img_off..].dup if img_off < payload.size
            end
          end
          pos += fsize
        end
      end
      nil
    end

    private def self.skip_id3_string(buf : Bytes, start : Int32, enc : UInt8) : Int32
      i = start
      if enc == 1 || enc == 2 # UTF-16 double-null terminated
        while i + 1 < buf.size
          if buf[i] == 0 && buf[i + 1] == 0
            return i + 2
          end
          i += 2
        end
      else
        while i < buf.size
          return i + 1 if buf[i] == 0
          i += 1
        end
      end
      buf.size
    end

    private def self.extract_flac_cover(io : File) : Bytes?
      io.pos = 4
      hdr = Bytes.new(4)
      loop do
        break unless io.read_fully?(hdr)
        is_last = (hdr[0] & 0x80) != 0
        block_type = hdr[0] & 0x7F
        block_len = (hdr[1].to_i << 16) | (hdr[2].to_i << 8) | hdr[3].to_i
        if block_type == 6 && block_len > 32 && block_len < 16_000_000 # PICTURE
          pic = Bytes.new(block_len)
          break unless io.read_fully?(pic)
          p = 4 # picture type
          mime_len = IO::ByteFormat::BigEndian.decode(UInt32, pic[p, 4]).to_i
          p += 4 + mime_len
          break if p + 4 > pic.size
          desc_len = IO::ByteFormat::BigEndian.decode(UInt32, pic[p, 4]).to_i
          p += 4 + desc_len + 16 # width, height, depth, colors
          break if p + 4 > pic.size
          data_len = IO::ByteFormat::BigEndian.decode(UInt32, pic[p, 4]).to_i
          p += 4
          return pic[p, data_len].dup if data_len > 0 && p + data_len <= pic.size
        else
          io.seek(block_len, IO::Seek::Current)
        end
        break if is_last
      end
      nil
    end

    private def self.extract_mp4_cover(io : File) : Bytes?
      file_size = io.size.to_i64
      io.pos = 0
      find_mp4_covr(io, 0_i64, file_size)
    end

    private def self.find_mp4_covr(io : File, start_pos : Int64, end_pos : Int64) : Bytes?
      pos = start_pos
      hdr = Bytes.new(8)
      while pos + 8 <= end_pos
        io.pos = pos
        break unless io.read_fully?(hdr)
        size = IO::ByteFormat::BigEndian.decode(UInt32, hdr[0, 4]).to_i64
        type = String.new(hdr[4, 4])
        hdr_len = 8_i64
        if size == 1
          ext = Bytes.new(8)
          break unless io.read_fully?(ext)
          size = IO::ByteFormat::BigEndian.decode(UInt64, ext).to_i64
          hdr_len = 16_i64
        elsif size == 0
          size = end_pos - pos
        end
        break if size < hdr_len || pos + size > end_pos

        body_start = pos + hdr_len
        body_end = pos + size

        case type
        when "moov", "udta", "ilst"
          if found = find_mp4_covr(io, body_start, body_end)
            return found
          end
        when "meta"
          if body_start + 4 < body_end
            if found = find_mp4_covr(io, body_start + 4, body_end)
              return found
            end
          end
        when "covr"
          sub_pos = body_start
          while sub_pos + 16 <= body_end
            io.pos = sub_pos
            break unless io.read_fully?(hdr)
            sub_size = IO::ByteFormat::BigEndian.decode(UInt32, hdr[0, 4]).to_i64
            sub_type = String.new(hdr[4, 4])
            break if sub_size < 16 || sub_pos + sub_size > body_end
            if sub_type == "data"
              img_len = (sub_size - 16).to_i
              if img_len > 0 && img_len < 16_000_000
                io.pos = sub_pos + 16
                img_buf = Bytes.new(img_len)
                return img_buf if io.read_fully?(img_buf)
              end
              break
            end
            sub_pos += sub_size
          end
        end

        pos += size
      end
      nil
    end
  end

  # Decodes compressed album art bytes (JPEG/PNG/WebP/etc.) into a square RGBA8
  # thumbnail using macOS ImageIO + CoreGraphics.
  module CoverArtDecoder
    {% if flag?(:darwin) && !flag?(:ios) %}
      @[Link(framework: "ImageIO")]
      @[Link(framework: "CoreGraphics")]
      @[Link(framework: "CoreFoundation")]
      private lib LibImg
        alias CFDataRef = Void*
        alias CGImageSourceRef = Void*
        alias CGImageRef = Void*
        alias CGColorSpaceRef = Void*
        alias CGContextRef = Void*

        struct CGPoint
          x : Float64
          y : Float64
        end

        struct CGSize
          width : Float64
          height : Float64
        end

        struct CGRect
          origin : CGPoint
          size : CGSize
        end

        fun cf_data_create = CFDataCreate(alloc : Void*, bytes : UInt8*, length : Int64) : CFDataRef
        fun cf_release = CFRelease(cf : Void*) : Void
        fun image_source_create = CGImageSourceCreateWithData(data : CFDataRef, opts : Void*) : CGImageSourceRef
        fun image_source_create_image = CGImageSourceCreateImageAtIndex(src : CGImageSourceRef, idx : LibC::SizeT, opts : Void*) : CGImageRef
        fun color_space_rgb = CGColorSpaceCreateDeviceRGB : CGColorSpaceRef
        fun bitmap_context_create = CGBitmapContextCreate(
          data : Void*,
          width : LibC::SizeT,
          height : LibC::SizeT,
          bits_per_component : LibC::SizeT,
          bytes_per_row : LibC::SizeT,
          space : CGColorSpaceRef,
          bitmap_info : UInt32,
        ) : CGContextRef
        fun context_set_interpolation = CGContextSetInterpolationQuality(ctx : CGContextRef, quality : Int32) : Void
        fun context_draw_image = CGContextDrawImage(ctx : CGContextRef, rect : CGRect, img : CGImageRef) : Void
        fun context_release = CGContextRelease(ctx : CGContextRef) : Void
        fun image_release = CGImageRelease(img : CGImageRef) : Void
        fun color_space_release = CGColorSpaceRelease(cs : CGColorSpaceRef) : Void
      end

      def self.decode_rgba(raw : Bytes, size : Int32 = 128) : Bytes?
        return nil if raw.empty? || size <= 0
        cf_data = LibImg.cf_data_create(Pointer(Void).null, raw.to_unsafe, raw.size.to_i64)
        return nil if cf_data.null?
        src = Pointer(Void).null
        img = Pointer(Void).null
        cs = Pointer(Void).null
        ctx = Pointer(Void).null
        begin
          src = LibImg.image_source_create(cf_data, Pointer(Void).null)
          return nil if src.null?
          img = LibImg.image_source_create_image(src, 0, Pointer(Void).null)
          return nil if img.null?

          out_bytes = Bytes.new(size * size * 4, 0_u8)
          cs = LibImg.color_space_rgb
          # kCGImageAlphaPremultipliedLast (1) | kCGBitmapByteOrder32Big (4 << 12) = RGBA8
          bitmap_info = 1_u32 | (4_u32 << 12)
          ctx = LibImg.bitmap_context_create(
            out_bytes.to_unsafe.as(Void*),
            size.to_u64,
            size.to_u64,
            8_u64,
            (size * 4).to_u64,
            cs,
            bitmap_info,
          )
          return nil if ctx.null?

          LibImg.context_set_interpolation(ctx, 3) # kCGInterpolationHigh
          rect = LibImg::CGRect.new(
            origin: LibImg::CGPoint.new(x: 0.0, y: 0.0),
            size: LibImg::CGSize.new(width: size.to_f64, height: size.to_f64),
          )
          LibImg.context_draw_image(ctx, rect, img)
          out_bytes
        ensure
          LibImg.context_release(ctx) unless ctx.null?
          LibImg.color_space_release(cs) unless cs.null?
          LibImg.image_release(img) unless img.null?
          LibImg.cf_release(src) unless src.null?
          LibImg.cf_release(cf_data)
        end
      rescue
        nil
      end
    {% else %}
      def self.decode_rgba(raw : Bytes, size : Int32 = 128) : Bytes?
        nil
      end
    {% end %}
  end
end
