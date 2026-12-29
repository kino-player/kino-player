module KinoPlayer
  # Native macOS top menu bar (`File -> Open...`, `File -> Open Subtitle...`,
  # `Playback -> ...`) and `NSOpenPanel` file dialog via Objective-C runtime FFI.
  module MacMenu
    enum Action
      OpenMedia
      OpenSubtitle
      AddToPlaylist
      OpenPlaylist
      SavePlaylist
      ClearPlaylist
      TogglePlaylist
      TogglePlayPause
      PrevTrack
      NextTrack
      SeekBackward
      SeekForward
      ToggleShuffle
      CycleRepeat
      NextVisualizer
      OpenMilkPreset
      FetchOnlinePreset
      ToggleFullscreen
      Quit
    end

    {% if flag?(:darwin) && !flag?(:ios) %}
      @[Link(framework: "AppKit")]
      @[Link(framework: "Foundation")]
      @[Link("objc")]
      private lib LibObjC
        alias Id = Void*
        alias Sel = Void*
        alias Cls = Void*
        alias Imp = (Id, Sel, Id -> Void)

        fun get_class = objc_getClass(name : LibC::Char*) : Cls
        fun register_name = sel_registerName(name : LibC::Char*) : Sel
        fun allocate_class_pair = objc_allocateClassPair(superclass : Cls, name : LibC::Char*, extra : LibC::SizeT) : Cls
        fun register_class_pair = objc_registerClassPair(cls : Cls) : Void
        fun class_add_method = class_addMethod(cls : Cls, name : Sel, imp : Void*, types : LibC::Char*) : UInt8

        fun objc_msg_send = objc_msgSend(receiver : Id, sel : Sel) : Id
      end

      private def self.msg_send_ptr : Pointer(Void)
        (->LibObjC.objc_msg_send).pointer
      end

      private def self.msg_id(r : LibObjC::Id, s : LibObjC::Sel) : LibObjC::Id
        LibObjC.objc_msg_send(r, s)
      end

      private def self.msg_int(r : LibObjC::Id, s : LibObjC::Sel) : Int64
        Proc(LibObjC::Id, LibObjC::Sel, Int64).new(msg_send_ptr, Pointer(Void).null).call(r, s)
      end

      private def self.msg_cstr(r : LibObjC::Id, s : LibObjC::Sel) : LibC::Char*
        Proc(LibObjC::Id, LibObjC::Sel, LibC::Char*).new(msg_send_ptr, Pointer(Void).null).call(r, s)
      end

      private def self.msg_id_id(r : LibObjC::Id, s : LibObjC::Sel, a : LibObjC::Id) : LibObjC::Id
        Proc(LibObjC::Id, LibObjC::Sel, LibObjC::Id, LibObjC::Id).new(msg_send_ptr, Pointer(Void).null).call(r, s, a)
      end

      private def self.msg_void_id(r : LibObjC::Id, s : LibObjC::Sel, a : LibObjC::Id) : Nil
        Proc(LibObjC::Id, LibObjC::Sel, LibObjC::Id, Void).new(msg_send_ptr, Pointer(Void).null).call(r, s, a)
      end

      private def self.msg_void_bool(r : LibObjC::Id, s : LibObjC::Sel, a : UInt8) : Nil
        Proc(LibObjC::Id, LibObjC::Sel, UInt8, Void).new(msg_send_ptr, Pointer(Void).null).call(r, s, a)
      end

      private def self.msg_void_ulong(r : LibObjC::Id, s : LibObjC::Sel, a : UInt64) : Nil
        Proc(LibObjC::Id, LibObjC::Sel, UInt64, Void).new(msg_send_ptr, Pointer(Void).null).call(r, s, a)
      end

      private def self.msg_id_ulong(r : LibObjC::Id, s : LibObjC::Sel, a : UInt64) : LibObjC::Id
        Proc(LibObjC::Id, LibObjC::Sel, UInt64, LibObjC::Id).new(msg_send_ptr, Pointer(Void).null).call(r, s, a)
      end

      private def self.msg_ulong(r : LibObjC::Id, s : LibObjC::Sel) : UInt64
        Proc(LibObjC::Id, LibObjC::Sel, UInt64).new(msg_send_ptr, Pointer(Void).null).call(r, s)
      end

      private def self.msg_id_cstr(r : LibObjC::Id, s : LibObjC::Sel, a : LibC::Char*) : LibObjC::Id
        Proc(LibObjC::Id, LibObjC::Sel, LibC::Char*, LibObjC::Id).new(msg_send_ptr, Pointer(Void).null).call(r, s, a)
      end

      private def self.msg_id_init_item(r : LibObjC::Id, s : LibObjC::Sel, title : LibObjC::Id, action : LibObjC::Sel, key : LibObjC::Id) : LibObjC::Id
        Proc(LibObjC::Id, LibObjC::Sel, LibObjC::Id, LibObjC::Sel, LibObjC::Id, LibObjC::Id).new(msg_send_ptr, Pointer(Void).null).call(r, s, title, action, key)
      end

      @@pending = Deque(Action).new
      @@installed = false
      @@target : LibObjC::Id = Pointer(Void).null

      private def self.ns_string(str : String) : LibObjC::Id
        cls = LibObjC.get_class("NSString")
        sel = LibObjC.register_name("stringWithUTF8String:")
        msg_id_cstr(cls, sel, str.to_unsafe)
      end

      private def self.alloc_init(class_name : String) : LibObjC::Id
        cls = LibObjC.get_class(class_name)
        obj = msg_id(cls, LibObjC.register_name("alloc"))
        msg_id(obj, LibObjC.register_name("init"))
      end

      private def self.make_menu(title : String) : LibObjC::Id
        cls = LibObjC.get_class("NSMenu")
        obj = msg_id(cls, LibObjC.register_name("alloc"))
        msg_id_id(obj, LibObjC.register_name("initWithTitle:"), ns_string(title))
      end

      private def self.add_item(
        menu : LibObjC::Id,
        title : String,
        selector : String?,
        key : String = "",
        *,
        modifiers : UInt64? = nil,
        target : LibObjC::Id = Pointer(Void).null,
      ) : LibObjC::Id
        cls = LibObjC.get_class("NSMenuItem")
        obj = msg_id(cls, LibObjC.register_name("alloc"))
        sel = selector ? LibObjC.register_name(selector) : Pointer(Void).null
        item = msg_id_init_item(
          obj,
          LibObjC.register_name("initWithTitle:action:keyEquivalent:"),
          ns_string(title),
          sel,
          ns_string(key),
        )
        unless target.null?
          msg_void_id(item, LibObjC.register_name("setTarget:"), target)
        end
        if mods = modifiers
          msg_void_ulong(item, LibObjC.register_name("setKeyEquivalentModifierMask:"), mods)
        end
        msg_void_id(menu, LibObjC.register_name("addItem:"), item)
        item
      end

      private def self.add_separator(menu : LibObjC::Id) : Nil
        cls = LibObjC.get_class("NSMenuItem")
        sep = msg_id(cls, LibObjC.register_name("separatorItem"))
        msg_void_id(menu, LibObjC.register_name("addItem:"), sep)
      end

      def self.push_action(action : Action) : Nil
        @@pending << action
      end

      def self.install : Nil
        return if @@installed
        @@installed = true

        ns_object = LibObjC.get_class("NSObject")
        target_cls = LibObjC.allocate_class_pair(ns_object, "KinoPlayerMenuTarget", 0)
        unless target_cls.null?
          add_handler = ->(name : String, cb : LibObjC::Imp) do
            LibObjC.class_add_method(target_cls, LibObjC.register_name(name), cb.pointer, "v@:@")
          end

          add_handler.call("openMedia:", ->(_s : LibObjC::Id, _c : LibObjC::Sel, _sender : LibObjC::Id) {
            MacMenu.push_action(Action::OpenMedia)
          })
          add_handler.call("openSubtitle:", ->(_s : LibObjC::Id, _c : LibObjC::Sel, _sender : LibObjC::Id) {
            MacMenu.push_action(Action::OpenSubtitle)
          })
          add_handler.call("addToPlaylist:", ->(_s : LibObjC::Id, _c : LibObjC::Sel, _sender : LibObjC::Id) {
            MacMenu.push_action(Action::AddToPlaylist)
          })
          add_handler.call("openPlaylist:", ->(_s : LibObjC::Id, _c : LibObjC::Sel, _sender : LibObjC::Id) {
            MacMenu.push_action(Action::OpenPlaylist)
          })
          add_handler.call("savePlaylist:", ->(_s : LibObjC::Id, _c : LibObjC::Sel, _sender : LibObjC::Id) {
            MacMenu.push_action(Action::SavePlaylist)
          })
          add_handler.call("clearPlaylist:", ->(_s : LibObjC::Id, _c : LibObjC::Sel, _sender : LibObjC::Id) {
            MacMenu.push_action(Action::ClearPlaylist)
          })
          add_handler.call("togglePlaylist:", ->(_s : LibObjC::Id, _c : LibObjC::Sel, _sender : LibObjC::Id) {
            MacMenu.push_action(Action::TogglePlaylist)
          })
          add_handler.call("togglePlayPause:", ->(_s : LibObjC::Id, _c : LibObjC::Sel, _sender : LibObjC::Id) {
            MacMenu.push_action(Action::TogglePlayPause)
          })
          add_handler.call("prevTrack:", ->(_s : LibObjC::Id, _c : LibObjC::Sel, _sender : LibObjC::Id) {
            MacMenu.push_action(Action::PrevTrack)
          })
          add_handler.call("nextTrack:", ->(_s : LibObjC::Id, _c : LibObjC::Sel, _sender : LibObjC::Id) {
            MacMenu.push_action(Action::NextTrack)
          })
          add_handler.call("seekBackward:", ->(_s : LibObjC::Id, _c : LibObjC::Sel, _sender : LibObjC::Id) {
            MacMenu.push_action(Action::SeekBackward)
          })
          add_handler.call("seekForward:", ->(_s : LibObjC::Id, _c : LibObjC::Sel, _sender : LibObjC::Id) {
            MacMenu.push_action(Action::SeekForward)
          })
          add_handler.call("toggleShuffle:", ->(_s : LibObjC::Id, _c : LibObjC::Sel, _sender : LibObjC::Id) {
            MacMenu.push_action(Action::ToggleShuffle)
          })
          add_handler.call("cycleRepeat:", ->(_s : LibObjC::Id, _c : LibObjC::Sel, _sender : LibObjC::Id) {
            MacMenu.push_action(Action::CycleRepeat)
          })
          add_handler.call("nextVisualizer:", ->(_s : LibObjC::Id, _c : LibObjC::Sel, _sender : LibObjC::Id) {
            MacMenu.push_action(Action::NextVisualizer)
          })
          add_handler.call("openMilkPreset:", ->(_s : LibObjC::Id, _c : LibObjC::Sel, _sender : LibObjC::Id) {
            MacMenu.push_action(Action::OpenMilkPreset)
          })
          add_handler.call("fetchOnlinePreset:", ->(_s : LibObjC::Id, _c : LibObjC::Sel, _sender : LibObjC::Id) {
            MacMenu.push_action(Action::FetchOnlinePreset)
          })
          add_handler.call("toggleFullscreen:", ->(_s : LibObjC::Id, _c : LibObjC::Sel, _sender : LibObjC::Id) {
            MacMenu.push_action(Action::ToggleFullscreen)
          })
          add_handler.call("quitPlayer:", ->(_s : LibObjC::Id, _c : LibObjC::Sel, _sender : LibObjC::Id) {
            MacMenu.push_action(Action::Quit)
          })

          LibObjC.register_class_pair(target_cls)
          @@target = msg_id(msg_id(target_cls, LibObjC.register_name("alloc")), LibObjC.register_name("init"))
        end

        ns_app_cls = LibObjC.get_class("NSApplication")
        app = msg_id(ns_app_cls, LibObjC.register_name("sharedApplication"))

        main_menu = make_menu("MainMenu")

        # App menu
        app_menu_item = add_item(main_menu, "Kino Player", nil)
        app_menu = make_menu("Kino Player")
        add_item(app_menu, "Quit Kino Player", "quitPlayer:", "q", target: @@target)
        msg_void_id(app_menu_item, LibObjC.register_name("setSubmenu:"), app_menu)

        # File menu
        file_menu_item = add_item(main_menu, "File", nil)
        file_menu = make_menu("File")
        cmd_mask = 1_u64 << 20 # NSEventModifierFlagCommand
        shift_cmd_mask = (1_u64 << 17) | cmd_mask
        add_item(file_menu, "Open Media…", "openMedia:", "o", modifiers: cmd_mask, target: @@target)
        add_item(file_menu, "Open Subtitle…", "openSubtitle:", "o", modifiers: shift_cmd_mask, target: @@target)
        msg_void_id(file_menu_item, LibObjC.register_name("setSubmenu:"), file_menu)

        # Playlist menu
        playlist_menu_item = add_item(main_menu, "Playlist", nil)
        playlist_menu = make_menu("Playlist")
        add_item(playlist_menu, "Add Files to Playlist…", "addToPlaylist:", "a", modifiers: shift_cmd_mask, target: @@target)
        add_separator(playlist_menu)
        add_item(playlist_menu, "Open Playlist (M3U8)…", "openPlaylist:", "p", modifiers: shift_cmd_mask, target: @@target)
        add_item(playlist_menu, "Save Playlist (M3U8)…", "savePlaylist:", "s", modifiers: cmd_mask, target: @@target)
        add_separator(playlist_menu)
        add_item(playlist_menu, "Clear Playlist", "clearPlaylist:", "", target: @@target)
        add_separator(playlist_menu)
        add_item(playlist_menu, "Show / Hide Playlist", "togglePlaylist:", "l", modifiers: cmd_mask, target: @@target)
        msg_void_id(playlist_menu_item, LibObjC.register_name("setSubmenu:"), playlist_menu)

        # Playback menu
        play_menu_item = add_item(main_menu, "Playback", nil)
        play_menu = make_menu("Playback")
        add_item(play_menu, "Play / Pause", "togglePlayPause:", " ", modifiers: 0_u64, target: @@target)
        add_item(play_menu, "Previous Track", "prevTrack:", "", target: @@target)
        add_item(play_menu, "Next Track", "nextTrack:", "", target: @@target)
        add_item(play_menu, "Rewind 10 Seconds", "seekBackward:", "[", modifiers: cmd_mask, target: @@target)
        add_item(play_menu, "Forward 10 Seconds", "seekForward:", "]", modifiers: cmd_mask, target: @@target)
        add_separator(play_menu)
        add_item(play_menu, "Toggle Shuffle", "toggleShuffle:", "", target: @@target)
        add_item(play_menu, "Cycle Repeat (Off / All / One)", "cycleRepeat:", "r", modifiers: cmd_mask, target: @@target)
        add_item(play_menu, "Toggle Playlist Panel", "togglePlaylist:", "l", modifiers: cmd_mask, target: @@target)
        add_separator(play_menu)
        add_item(play_menu, "Next Visualizer Preset", "nextVisualizer:", "v", modifiers: cmd_mask, target: @@target)
        add_item(play_menu, "Open .milk Preset…", "openMilkPreset:", "", target: @@target)
        add_item(play_menu, "Fetch Random Online .milk Preset", "fetchOnlinePreset:", "v", modifiers: shift_cmd_mask, target: @@target)
        add_item(play_menu, "Toggle Fullscreen", "toggleFullscreen:", "f", modifiers: cmd_mask, target: @@target)
        msg_void_id(play_menu_item, LibObjC.register_name("setSubmenu:"), play_menu)

        msg_void_id(app, LibObjC.register_name("setMainMenu:"), main_menu)
      end

      def self.drain_actions(& : Action ->) : Nil
        while action = @@pending.shift?
          yield action
        end
      end

      # Configures the macOS green traffic-light button to perform a normal window
      # maximize/zoom (`zoom:`) instead of entering native Space fullscreen.
      def self.configure_zoom_button(ns_window : Void*) : Nil
        return if ns_window.null?
        # Clear NSWindowCollectionBehaviorFullScreenPrimary (1 << 7) and set FullScreenNone (1 << 9)
        behavior = msg_ulong(ns_window, LibObjC.register_name("collectionBehavior"))
        behavior = (behavior & ~(1_u64 << 7)) | (1_u64 << 9)
        msg_void_ulong(ns_window, LibObjC.register_name("setCollectionBehavior:"), behavior)

        # NSWindowZoomButton == 2; use `zoom:` (not `performZoom:`, which calls performClick: on the button!)
        zoom_btn = msg_id_ulong(ns_window, LibObjC.register_name("standardWindowButton:"), 2_u64)
        unless zoom_btn.null?
          msg_void_id(zoom_btn, LibObjC.register_name("setTarget:"), ns_window)
          msg_void_id(zoom_btn, LibObjC.register_name("setAction:"), LibObjC.register_name("zoom:"))
        end
      end

      # Opens a native macOS `NSOpenPanel` allowing one or more files.
      def self.open_files_dialog(title : String, extensions : Array(String)? = nil, *, multiple : Bool = true) : Array(String)
        panel_cls = LibObjC.get_class("NSOpenPanel")
        panel = msg_id(panel_cls, LibObjC.register_name("openPanel"))
        msg_void_id(panel, LibObjC.register_name("setTitle:"), ns_string(title))
        msg_void_bool(panel, LibObjC.register_name("setCanChooseFiles:"), 1_u8)
        msg_void_bool(panel, LibObjC.register_name("setCanChooseDirectories:"), 0_u8)
        msg_void_bool(panel, LibObjC.register_name("setAllowsMultipleSelection:"), multiple ? 1_u8 : 0_u8)

        if exts = extensions
          arr_cls = LibObjC.get_class("NSMutableArray")
          arr = msg_id(arr_cls, LibObjC.register_name("array"))
          exts.each do |ext|
            msg_void_id(arr, LibObjC.register_name("addObject:"), ns_string(ext))
          end
          msg_void_id(panel, LibObjC.register_name("setAllowedFileTypes:"), arr)
        end

        response = msg_int(panel, LibObjC.register_name("runModal"))
        return [] of String unless response == 1_i64 # NSModalResponseOK

        urls = msg_id(panel, LibObjC.register_name("URLs"))
        return [] of String if urls.null?
        count = msg_ulong(urls, LibObjC.register_name("count"))
        result = [] of String
        count.times do |i|
          url = msg_id_ulong(urls, LibObjC.register_name("objectAtIndex:"), i)
          next if url.null?
          ns_path = msg_id(url, LibObjC.register_name("path"))
          next if ns_path.null?
          cstr = msg_cstr(ns_path, LibObjC.register_name("UTF8String"))
          next if cstr.null?
          result << String.new(cstr)
        end
        result
      end

      def self.open_file_dialog(title : String, extensions : Array(String)? = nil) : String?
        open_files_dialog(title, extensions, multiple: false).first?
      end

      # Opens a native macOS `NSSavePanel` and returns the chosen path or `nil`.
      def self.save_file_dialog(title : String, default_name : String = "playlist.m3u8", extensions : Array(String)? = ["m3u8", "m3u"]) : String?
        panel_cls = LibObjC.get_class("NSSavePanel")
        panel = msg_id(panel_cls, LibObjC.register_name("savePanel"))
        msg_void_id(panel, LibObjC.register_name("setTitle:"), ns_string(title))
        msg_void_id(panel, LibObjC.register_name("setNameFieldStringValue:"), ns_string(default_name))

        if exts = extensions
          arr_cls = LibObjC.get_class("NSMutableArray")
          arr = msg_id(arr_cls, LibObjC.register_name("array"))
          exts.each do |ext|
            msg_void_id(arr, LibObjC.register_name("addObject:"), ns_string(ext))
          end
          msg_void_id(panel, LibObjC.register_name("setAllowedFileTypes:"), arr)
        end

        response = msg_int(panel, LibObjC.register_name("runModal"))
        return nil unless response == 1_i64 # NSModalResponseOK

        url = msg_id(panel, LibObjC.register_name("URL"))
        return nil if url.null?
        ns_path = msg_id(url, LibObjC.register_name("path"))
        return nil if ns_path.null?
        cstr = msg_cstr(ns_path, LibObjC.register_name("UTF8String"))
        return nil if cstr.null?
        String.new(cstr)
      end
    {% else %}
      def self.install : Nil
      end

      def self.push_action(action : Action) : Nil
      end

      def self.drain_actions(& : Action ->) : Nil
      end

      def self.open_files_dialog(title : String, extensions : Array(String)? = nil, *, multiple : Bool = true) : Array(String)
        [] of String
      end

      def self.open_file_dialog(title : String, extensions : Array(String)? = nil) : String?
        nil
      end

      def self.save_file_dialog(title : String, default_name : String = "playlist.m3u8", extensions : Array(String)? = ["m3u8", "m3u"]) : String?
        nil
      end
    {% end %}
  end
end
