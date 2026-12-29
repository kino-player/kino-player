require "./metadata"

module KinoPlayer
  enum RepeatMode
    None
    All
    One

    def next_mode : RepeatMode
      case self
      in .none? then RepeatMode::All
      in .all?  then RepeatMode::One
      in .one?  then RepeatMode::None
      end
    end
  end

  record PlaylistItem,
    path : String,
    title : String,
    artist : String = "",
    album : String = "",
    duration : Float64 = -1.0 do
    def display_title : String
      if !@title.empty?
        @title
      else
        stem = File.basename(@path, File.extname(@path))
        stem.empty? ? File.basename(@path) : stem
      end
    end

    def display_subtitle : String
      if !@artist.empty? && !@album.empty?
        "#{@artist} — #{@album}"
      elsif !@artist.empty?
        @artist
      elsif !@album.empty?
        @album
      else
        ext = File.extname(@path).lstrip('.').upcase
        parent = File.basename(File.dirname(@path))
        if !parent.empty? && parent != "." && parent != "/"
          ext.empty? ? parent : "#{parent} · #{ext}"
        else
          ext.empty? ? "Media" : ext
        end
      end
    end
  end

  # Manages an ordered media playlist with M3U/M3U8 import & export,
  # Fisher-Yates shuffle order, and Repeat None/All/One auto-advance logic.
  class Playlist
    getter items : Array(PlaylistItem) = [] of PlaylistItem
    getter current_index : Int32 = -1
    getter? shuffle : Bool = false
    getter repeat_mode : RepeatMode = RepeatMode::None
    getter revision : UInt64 = 0_u64

    @shuffle_order : Array(Int32) = [] of Int32
    @shuffle_pos : Int32 = -1
    @rng : Random

    def initialize(@rng : Random = Random.new)
    end

    def empty? : Bool
      @items.empty?
    end

    def size : Int32
      @items.size
    end

    def current_item : PlaylistItem?
      return nil if @current_index < 0 || @current_index >= @items.size
      @items[@current_index]
    end

    def add(path : String, *, title : String = "", artist : String = "", album : String = "", duration : Float64 = -1.0) : Int32
      idx = @items.size
      meta = if title.empty? || (artist.empty? && album.empty?)
               MetadataReader.read(path)
             else
               TrackMetadata.new
             end
      resolved_title = title.empty? ? meta.title : title
      resolved_artist = artist.empty? ? meta.artist : artist
      resolved_album = album.empty? ? meta.album : album
      resolved_duration = duration >= 0.0 ? duration : meta.duration
      if resolved_title.empty?
        stem = File.basename(path, File.extname(path))
        resolved_title = stem.empty? ? File.basename(path) : stem
      end
      @items << PlaylistItem.new(path, resolved_title, resolved_artist, resolved_album, resolved_duration)
      rebuild_shuffle_order!
      bump!
      idx
    end

    # Reorders an item from `from_index` to `to_index` (used by drag-and-drop).
    def move(from_index : Int32, to_index : Int32) : Bool
      return false if from_index < 0 || from_index >= @items.size
      return false if to_index < 0 || to_index >= @items.size
      return false if from_index == to_index

      item = @items.delete_at(from_index)
      @items.insert(to_index, item)

      if @current_index == from_index
        @current_index = to_index
      elsif from_index < @current_index && @current_index <= to_index
        @current_index -= 1
      elsif to_index <= @current_index && @current_index < from_index
        @current_index += 1
      end

      rebuild_shuffle_order!
      bump!
      true
    end

    def remove_at(index : Int32) : Bool
      return false if index < 0 || index >= @items.size
      @items.delete_at(index)
      if @items.empty?
        @current_index = -1
      elsif index < @current_index
        @current_index -= 1
      elsif index == @current_index
        @current_index = {@current_index, @items.size - 1}.min
      end
      rebuild_shuffle_order!
      bump!
      true
    end

    def move_up(index : Int32) : Bool
      return false if index <= 0 || index >= @items.size
      @items[index - 1], @items[index] = @items[index], @items[index - 1]
      if @current_index == index
        @current_index = index - 1
      elsif @current_index == index - 1
        @current_index = index
      end
      rebuild_shuffle_order!
      bump!
      true
    end

    def move_down(index : Int32) : Bool
      return false if index < 0 || index >= @items.size - 1
      @items[index + 1], @items[index] = @items[index], @items[index + 1]
      if @current_index == index
        @current_index = index + 1
      elsif @current_index == index + 1
        @current_index = index
      end
      rebuild_shuffle_order!
      bump!
      true
    end

    def clear : Nil
      @items.clear
      @current_index = -1
      @shuffle_order.clear
      @shuffle_pos = -1
      bump!
    end

    def select(index : Int32) : PlaylistItem?
      return nil if index < 0 || index >= @items.size
      @current_index = index
      sync_shuffle_pos!
      bump!
      @items[@current_index]
    end

    def toggle_shuffle : Bool
      @shuffle = !@shuffle
      rebuild_shuffle_order!
      bump!
      @shuffle
    end

    def shuffle=(value : Bool) : Bool
      return value if @shuffle == value
      @shuffle = value
      rebuild_shuffle_order!
      bump!
      value
    end

    def cycle_repeat : RepeatMode
      @repeat_mode = @repeat_mode.next_mode
      bump!
      @repeat_mode
    end

    def repeat_mode=(mode : RepeatMode) : RepeatMode
      @repeat_mode = mode
      bump!
      mode
    end

    # Advances to the next track when the current track finishes naturally,
    # respecting `repeat_mode` (One/All/None) and `shuffle?`.
    def advance_on_end : PlaylistItem?
      return nil if @items.empty?

      if @repeat_mode.one? && @current_index >= 0 && @current_index < @items.size
        return @items[@current_index]
      end

      advance_next(wrap: @repeat_mode.all?)
    end

    # Manual "Next Track" button: always wraps if Repeat::All or if shuffle loops.
    def next_track : PlaylistItem?
      return nil if @items.empty?
      advance_next(wrap: @repeat_mode.all? || @items.size > 1)
    end

    # Manual "Previous Track" button.
    def prev_track : PlaylistItem?
      return nil if @items.empty?
      if @shuffle
        rebuild_shuffle_order! if @shuffle_order.size != @items.size
        if @shuffle_pos > 0
          @shuffle_pos -= 1
        elsif @repeat_mode.all?
          @shuffle_pos = @shuffle_order.size - 1
        else
          @shuffle_pos = 0
        end
        @current_index = @shuffle_order[@shuffle_pos]
      else
        if @current_index > 0
          @current_index -= 1
        elsif @repeat_mode.all?
          @current_index = @items.size - 1
        else
          @current_index = 0
        end
      end
      bump!
      @items[@current_index]
    end

    # Parses an M3U / M3U8 playlist file, resolving relative paths against the playlist directory.
    def load_m3u8(file_path : String, *, replace : Bool = true) : Int32
      content = File.read(file_path)
      base_dir = File.dirname(File.expand_path(file_path))
      parse_m3u8(content, base_dir: base_dir, replace: replace)
    end

    def parse_m3u8(content : String, *, base_dir : String = ".", replace : Bool = true) : Int32
      clear if replace
      added = 0
      pending_title = ""
      pending_duration = -1.0

      text = content.lchop('\uFEFF') # Strip UTF-8 BOM if present
      text.each_line do |raw_line|
        line = raw_line.strip
        next if line.empty?

        if line.starts_with?("#EXTINF:")
          meta = line[8..]
          if comma = meta.index(',')
            pending_duration = meta[0...comma].strip.to_f64? || -1.0
            pending_title = meta[(comma + 1)..].strip
          else
            pending_duration = meta.strip.to_f64? || -1.0
            pending_title = ""
          end
        elsif line.starts_with?('#')
          next
        else
          resolved = if line.starts_with?('/') || line.includes?("://")
                       line
                     else
                       File.expand_path(line, base_dir)
                     end
          add(resolved, title: pending_title, duration: pending_duration)
          pending_title = ""
          pending_duration = -1.0
          added += 1
        end
      end
      added
    end

    # Serializes the playlist to standard UTF-8 `#EXTM3U` format.
    def to_m3u8 : String
      String.build do |io|
        io << "#EXTM3U\n"
        @items.each do |item|
          dur = item.duration >= 0.0 ? item.duration.round.to_i : -1
          io << "#EXTINF:" << dur << ',' << item.display_title << '\n'
          io << item.path << '\n'
        end
      end
    end

    def save_m3u8(file_path : String) : Nil
      File.write(file_path, to_m3u8)
    end

    private def advance_next(*, wrap : Bool) : PlaylistItem?
      if @shuffle
        rebuild_shuffle_order! if @shuffle_order.size != @items.size
        if @shuffle_pos + 1 < @shuffle_order.size
          @shuffle_pos += 1
          @current_index = @shuffle_order[@shuffle_pos]
          bump!
          return @items[@current_index]
        elsif wrap
          reshuffle_all!
          @shuffle_pos = 0
          @current_index = @shuffle_order[0]
          bump!
          return @items[@current_index]
        else
          return nil
        end
      else
        if @current_index + 1 < @items.size
          @current_index += 1
          bump!
          return @items[@current_index]
        elsif wrap
          @current_index = 0
          bump!
          return @items[@current_index]
        else
          return nil
        end
      end
    end

    private def rebuild_shuffle_order! : Nil
      @shuffle_order = (0...@items.size).to_a
      if @shuffle && @shuffle_order.size > 1
        # Keep current track at position 0, shuffle the rest
        if @current_index >= 0 && @current_index < @items.size
          @shuffle_order.delete(@current_index)
          @shuffle_order.shuffle!(@rng)
          @shuffle_order.unshift(@current_index)
          @shuffle_pos = 0
        else
          @shuffle_order.shuffle!(@rng)
          @shuffle_pos = -1
        end
      else
        sync_shuffle_pos!
      end
    end

    private def reshuffle_all! : Nil
      @shuffle_order = (0...@items.size).to_a
      @shuffle_order.shuffle!(@rng) if @shuffle_order.size > 1
    end

    private def sync_shuffle_pos! : Nil
      if @current_index < 0 || @shuffle_order.empty?
        @shuffle_pos = -1
      else
        @shuffle_pos = @shuffle_order.index(@current_index) || 0
      end
    end

    private def bump! : Nil
      @revision &+= 1
    end
  end
end
