require "kino"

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

  # Audio/container tag & cover-art reader backed by `Kino::Metadata`
  # (ID3v1/v2, FLAC, Ogg, MP4/MOV, MKV, AVI, CAF, ASF, FLV, trackers, retro).
  module MetadataReader
    COVER_FILENAMES = ["cover.jpg", "cover.jpeg", "cover.png", "folder.jpg", "front.jpg", "album.jpg", "artwork.jpg", "artwork.png"]

    def self.read(path : String) : TrackMetadata
      return TrackMetadata.new unless File.file?(path)
      meta = Kino::Metadata.read(path)
      TrackMetadata.new(
        title: meta.title || "",
        artist: meta.artist || "",
        album: meta.album || "",
        duration: -1.0,
      )
    rescue
      TrackMetadata.new
    end

    def self.read_cover_art(path : String) : Bytes?
      return nil unless File.file?(path)

      embedded = Kino::Metadata.read(path).cover_art_bytes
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
