#include "autotype_channel.h"

#include <X11/Xlib.h>
#include <X11/XKBlib.h>
#include <X11/Xatom.h>
#include <X11/keysym.h>
#include <X11/extensions/XTest.h>
#include <gdk/gdk.h>
#include <gdk/gdkx.h>

#include <cstdint>
#include <cstring>
#include <optional>
#include <string>
#include <utility>
#include <vector>

namespace {

const char kChannelName[] = "keestone/autotype";

struct PickerEntry {
  std::string title;
  std::string username;
  std::string folded_title;
  std::string folded_username;
};

enum PickerColumn { kTitle, kUsername, kIndex, kColumnCount };

struct AutotypeState {
  FlMethodChannel* channel = nullptr;
  GtkWindow* main_window = nullptr;
  GtkWindow* picker = nullptr;
  GtkSearchEntry* search = nullptr;
  GtkTreeView* results = nullptr;
  GtkLabel* empty_label = nullptr;
  GtkWidget* scroller = nullptr;
  FlMethodCall* picker_call = nullptr;
  std::vector<PickerEntry> entries;
  std::optional<int> picked_index;
  std::optional<guint16> search_enter_keycode;
  Display* display = nullptr;
  GdkDisplay* gdk_display = nullptr;
  Window root = 0;
  Atom active_window = None;
  Window target = None;
  Time hotkey_time = CurrentTime;
  int64_t request_id = 0;
  bool claimed = false;
  KeyCode hotkey_key = 0;
  unsigned int hotkey_modifiers = 0;
  unsigned int num_lock = 0;
  bool hotkey_down = false;
  guint event_source = 0;
};

AutotypeState g_state;

// X11 reports request errors asynchronously, including failed key grabs.
bool g_x_request_failed = false;
int record_x_error(Display*, XErrorEvent*) {
  g_x_request_failed = true;
  return 0;
}

Window active_window() {
  Atom type = None;
  int format = 0;
  unsigned long count = 0, remaining = 0;
  unsigned char* bytes = nullptr;
  Window window = None;
  if (XGetWindowProperty(g_state.display, g_state.root, g_state.active_window,
                         0, 1, False, XA_WINDOW, &type, &format, &count,
                         &remaining, &bytes) == Success &&
      type == XA_WINDOW && format == 32 && count == 1 && bytes) {
    window = *reinterpret_cast<const Window*>(bytes);
  }
  if (bytes) XFree(bytes);
  return window;
}

void dispatch_hotkey(Time time) {
  if (g_state.claimed) return;
  g_state.target = active_window();
  GdkWindow* main_window = gtk_widget_get_window(GTK_WIDGET(g_state.main_window));
  if (main_window && g_state.target == GDK_WINDOW_XID(main_window)) {
    g_state.target = None;
  }
  g_state.hotkey_time = time;
  g_autoptr(FlValue) id = fl_value_new_int(++g_state.request_id);
  fl_method_channel_invoke_method(g_state.channel, "hotkeyPressed", id,
                                  nullptr, nullptr, nullptr);
}

void update_hotkey_grab(KeyCode key, unsigned int modifiers, bool grab) {
  const unsigned int masks[] = {0, LockMask, g_state.num_lock,
                                LockMask | g_state.num_lock};
  for (unsigned int mask : masks) {
    if (grab) {
      XGrabKey(g_state.display, key, modifiers | mask, g_state.root, False,
               GrabModeAsync, GrabModeAsync);
    } else {
      XUngrabKey(g_state.display, key, modifiers | mask, g_state.root);
    }
  }
}

bool set_hotkey(FlValue* arguments) {
  Display* display = g_state.display;
  if (!arguments || fl_value_get_type(arguments) == FL_VALUE_TYPE_NULL) {
    if (g_state.hotkey_key) {
      update_hotkey_grab(g_state.hotkey_key, g_state.hotkey_modifiers, false);
    }
    XFlush(display);
    g_state.hotkey_key = 0;
    g_state.hotkey_down = false;
    return true;
  }
  if (fl_value_get_type(arguments) != FL_VALUE_TYPE_LIST ||
      fl_value_get_length(arguments) != 2) return false;
  FlValue* name = fl_value_get_list_value(arguments, 0);
  FlValue* modifier_value = fl_value_get_list_value(arguments, 1);
  if (fl_value_get_type(name) != FL_VALUE_TYPE_STRING ||
      fl_value_get_type(modifier_value) != FL_VALUE_TYPE_INT) return false;

  const auto flags = fl_value_get_int(modifier_value);
  if (flags < 0 || flags > 15 || !(flags & 11)) return false;
  const char* key_name = fl_value_get_string(name);
  KeySym symbol = XStringToKeysym(key_name);
  if (!((symbol >= XK_A && symbol <= XK_Z) || (symbol >= XK_0 && symbol <= XK_9) ||
        (symbol >= XK_F1 && symbol <= XK_F12))) return false;
  const KeyCode key = XKeysymToKeycode(display, symbol);
  if (!key) return false;

  const unsigned int alt = XkbKeysymToModifiers(display, XK_Alt_L);
  const unsigned int super = XkbKeysymToModifiers(display, XK_Super_L);
  if ((flags & 2 && !alt) || (flags & 8 && !super)) return false;
  const unsigned int modifiers = ((flags & 1) ? ControlMask : 0) |
      ((flags & 2) ? alt : 0) | ((flags & 4) ? ShiftMask : 0) |
      ((flags & 8) ? super : 0);
  if (modifiers & (LockMask | g_state.num_lock)) return false;
  if (key == g_state.hotkey_key && modifiers == g_state.hotkey_modifiers) return true;

  XErrorHandler previous = XSetErrorHandler(record_x_error);
  g_x_request_failed = false;
  update_hotkey_grab(key, modifiers, true);
  XSync(display, False);
  if (g_x_request_failed) {
    update_hotkey_grab(key, modifiers, false);
    XSync(display, False);
  }
  XSetErrorHandler(previous);
  if (g_x_request_failed) return false;
  if (g_state.hotkey_key) {
    update_hotkey_grab(g_state.hotkey_key, g_state.hotkey_modifiers, false);
  }
  XFlush(display);
  g_state.hotkey_key = key;
  g_state.hotkey_modifiers = modifiers;
  g_state.hotkey_down = false;
  return true;
}

// Only drain the dedicated connection so GTK keeps all of its own events.
gboolean poll_x_events(gpointer) {
  Display* display = g_state.display;
  if (display == nullptr) return G_SOURCE_CONTINUE;
  while (XPending(display) > 0) {
    XEvent event;
    XNextEvent(display, &event);
    if (event.type == KeyRelease && event.xkey.keycode == g_state.hotkey_key) {
      g_state.hotkey_down = false;
    } else if (event.type == KeyPress && !g_state.hotkey_down &&
        event.xkey.keycode == g_state.hotkey_key &&
        (event.xkey.state & (0xff & ~(LockMask | g_state.num_lock))) ==
            g_state.hotkey_modifiers) {
      g_state.hotkey_down = true;
      dispatch_hotkey(event.xkey.time);
    }
  }
  return G_SOURCE_CONTINUE;
}

void restore_target() {
  if (!g_state.claimed || active_window() == g_state.target) return;
  XEvent event = {};
  event.xclient.type = ClientMessage;
  event.xclient.window = g_state.target;
  event.xclient.message_type = g_state.active_window;
  event.xclient.format = 32;
  event.xclient.data.l[0] = 1;  // Application request.
  const guint32 user_time = gdk_x11_display_get_user_time(g_state.gdk_display);
  // X server timestamps wrap at 32 bits. Use the picker click or key event
  // when it is newer than the global hotkey.
  const auto since_hotkey = static_cast<int32_t>(user_time - g_state.hotkey_time);
  event.xclient.data.l[1] = user_time != 0 && since_hotkey > 0
      ? user_time : g_state.hotkey_time;
  event.xclient.data.l[2] = active_window();
  XSendEvent(g_state.display, g_state.root, False,
             SubstructureRedirectMask | SubstructureNotifyMask, &event);
  XFlush(g_state.display);
}

bool target_ready() {
  if (!g_state.claimed || active_window() != g_state.target) return false;
  XkbStateRec keyboard;
  if (XkbGetState(g_state.display, XkbUseCoreKbd, &keyboard) != Success ||
      keyboard.base_mods != 0 || keyboard.latched_mods != 0 ||
      g_state.hotkey_down) {
    return false;
  }

  // Check the actual keyboard focus as well as the window manager's property.
  // Tab can move focus to any descendant of the original client window.
  Display* xdisplay = GDK_DISPLAY_XDISPLAY(g_state.gdk_display);
  Window focus;
  int revert;
  XGetInputFocus(xdisplay, &focus, &revert);
  while (focus != None && focus != PointerRoot && focus != g_state.root) {
    if (focus == g_state.target) return true;
    Window root, parent, *children = nullptr;
    unsigned int count = 0;
    gdk_x11_display_error_trap_push(g_state.gdk_display);
    Status queried = XQueryTree(xdisplay, focus, &root, &parent, &children, &count);
    int error = gdk_x11_display_error_trap_pop(g_state.gdk_display);
    if (children) XFree(children);
    if (!queried || error != 0) break;
    focus = parent;
  }
  return false;
}

bool send_key(Display* display, KeyCode keycode, bool down) {
  return XTestFakeKeyEvent(display, keycode, down ? True : False, CurrentTime);
}

bool press_keycode(Display* display, KeyCode keycode) {
  if (!keycode) return false;
  bool down = send_key(display, keycode, true);
  bool up = send_key(display, keycode, false);
  XSync(display, False);
  return down && up;
}

struct KeyStroke {
  KeyCode key = 0;
  bool shift = false;
  bool level3 = false;
};

bool type_text(Display* display, const char* utf8, size_t length) {
  // Resolve every character against the active XKB layout and lock state
  // before sending text. Unmapped characters would otherwise be dropped.
  XkbStateRec keyboard;
  if (XkbGetState(display, XkbUseCoreKbd, &keyboard) != Success) return false;
  const KeyCode shift_key = XKeysymToKeycode(display, XK_Shift_L);
  const KeyCode level3_key = XKeysymToKeycode(display, XK_ISO_Level3_Shift);
  const unsigned int level3_mask = level3_key
      ? XkbKeysymToModifiers(display, XK_ISO_Level3_Shift) : 0;
  int first, last;
  XDisplayKeycodes(display, &first, &last);
  std::vector<KeyStroke> strokes;
  const char* end = utf8 + length;
  for (const char* start = utf8; start < end; start = g_utf8_next_char(start)) {
    gunichar cp = g_utf8_get_char_validated(start, end - start);
    if (cp == static_cast<gunichar>(-1) || cp == static_cast<gunichar>(-2)) {
      return false;
    }
    const KeySym wanted = cp <= 0xff ? cp : 0x01000000 + cp;
    KeyStroke stroke;
    for (unsigned int level = 0; level < 4 && !stroke.key; ++level) {
      bool shift = level & 1, level3 = level & 2;
      if ((shift && !shift_key) || (level3 && !level3_mask)) continue;
      unsigned int mods = keyboard.mods | (shift ? ShiftMask : 0) |
                          (level3 ? level3_mask : 0);
      for (int key = first; key <= last; ++key) {
        KeySym actual = NoSymbol;
        unsigned int consumed;
        if (XkbLookupKeySym(display, static_cast<KeyCode>(key),
                            XkbBuildCoreState(mods, keyboard.group), &consumed,
                            &actual) && actual == wanted) {
          stroke = {static_cast<KeyCode>(key), shift, level3};
          break;
        }
      }
    }
    if (!stroke.key) return false;
    strokes.push_back(stroke);
  }
  for (const auto& stroke : strokes) {
    if (!target_ready()) return false;
    bool sent = true;
    if (stroke.shift) sent = send_key(display, shift_key, true);
    if (stroke.level3) sent = send_key(display, level3_key, true) && sent;
    if (sent) sent = press_keycode(display, stroke.key);
    if (stroke.level3) sent = send_key(display, level3_key, false) && sent;
    if (stroke.shift) sent = send_key(display, shift_key, false) && sent;
    XSync(display, False);
    if (!sent) return false;
  }
  return true;
}

bool press_named_key(Display* display, const std::string& key) {
  KeySym sym;
  if (key == "tab") sym = XK_Tab;
  else if (key == "enter") sym = XK_Return;
  else if (key == "space") sym = XK_space;
  else if (key == "up") sym = XK_Up;
  else if (key == "down") sym = XK_Down;
  else if (key == "left") sym = XK_Left;
  else if (key == "right") sym = XK_Right;
  else if (key == "home") sym = XK_Home;
  else if (key == "end") sym = XK_End;
  else if (key == "insert") sym = XK_Insert;
  else if (key == "delete") sym = XK_Delete;
  else if (key == "backspace") sym = XK_BackSpace;
  else if (key == "escape") sym = XK_Escape;
  else if (key == "pgup") sym = XK_Prior;
  else if (key == "pgdn") sym = XK_Next;
  else if (key == "add") sym = XK_plus;
  else if (key == "subtract") sym = XK_minus;
  else if (key == "multiply") sym = XK_asterisk;
  else if (key == "divide") sym = XK_slash;
  else if (key == "capslock") sym = XK_Caps_Lock;
  else return false;
  return press_keycode(display, XKeysymToKeycode(display, sym));
}

bool select_all(Display* display, KeyCode ctrl, KeyCode a) {
  const bool selected = send_key(display, ctrl, true) && press_keycode(display, a);
  const bool released = send_key(display, ctrl, false);
  XSync(display, False);
  return selected && released;
}

bool select_all_with_hotkey_suspended(Display* display, KeyCode ctrl, KeyCode a) {
  const XErrorHandler previous = XSetErrorHandler(record_x_error);
  g_x_request_failed = false;
  // Keep other clients from taking Ctrl+A while our grabs are suspended.
  // Use the grabbing connection for every request until XUngrabServer.
  XGrabServer(display);
  update_hotkey_grab(a, ControlMask, false);
  const bool selected = select_all(display, ctrl, a) && !g_x_request_failed;

  g_x_request_failed = false;
  update_hotkey_grab(a, ControlMask, true);
  XSync(display, False);
  const bool restored = !g_x_request_failed;
  if (!restored) {
    update_hotkey_grab(a, ControlMask, false);
    g_state.hotkey_key = 0;
    g_state.hotkey_down = false;
  }
  XUngrabServer(display);
  XSync(display, False);
  XSetErrorHandler(previous);
  return selected && restored;
}

bool clear_field(Display* display) {
  KeyCode ctrl = XKeysymToKeycode(display, XK_Control_L);
  KeyCode a = XKeysymToKeycode(display, XK_a);
  KeyCode del = XKeysymToKeycode(display, XK_Delete);
  if (!ctrl || !a || !del) return false;
  const bool hotkey_conflicts = g_state.hotkey_key == a &&
                                g_state.hotkey_modifiers == ControlMask;
  const bool selected = hotkey_conflicts
      ? select_all_with_hotkey_suspended(display, ctrl, a)
      : select_all(display, ctrl, a);
  return selected && target_ready() && press_keycode(display, del);
}

void close_picker() {
  if (g_state.picker) gtk_widget_destroy(GTK_WIDGET(g_state.picker));
}

void picker_destroyed(GtkWidget*, gpointer) {
  const auto index = g_state.picked_index;
  g_state.picked_index.reset();
  g_state.search_enter_keycode.reset();
  g_state.picker = nullptr;
  g_state.search = nullptr;
  g_state.results = nullptr;
  g_state.empty_label = nullptr;
  g_state.scroller = nullptr;
  g_state.entries.clear();
  g_autoptr(FlMethodCall) call = g_steal_pointer(&g_state.picker_call);
  if (call) {
    g_autoptr(FlValue) result = index ? fl_value_new_int(*index) : nullptr;
    fl_method_call_respond_success(call, result, nullptr);
  }
}

void filter_picker(GtkEditable* search, gpointer) {
  if (!g_state.results) return;
  g_autofree gchar* input = g_strdup(gtk_entry_get_text(GTK_ENTRY(search)));
  g_autofree gchar* query = g_utf8_casefold(g_strstrip(input), -1);
  auto* store = GTK_LIST_STORE(gtk_tree_view_get_model(g_state.results));
  gtk_list_store_clear(store);
  int count = 0;
  for (size_t i = 0; i < g_state.entries.size(); ++i) {
    const auto& entry = g_state.entries[i];
    if (entry.folded_title.find(query) == std::string::npos &&
        entry.folded_username.find(query) == std::string::npos) {
      continue;
    }
    GtkTreeIter row;
    gtk_list_store_append(store, &row);
    gtk_list_store_set(store, &row, kTitle, entry.title.c_str(),
                       kUsername, entry.username.c_str(),
                       kIndex, static_cast<int>(i), -1);
    ++count;
  }
  gtk_widget_set_visible(g_state.scroller, count != 0);
  gtk_widget_set_visible(GTK_WIDGET(g_state.empty_label), count == 0);
  GtkTreeIter first;
  if (gtk_tree_model_get_iter_first(GTK_TREE_MODEL(store), &first)) {
    gtk_tree_selection_select_iter(gtk_tree_view_get_selection(g_state.results),
                                   &first);
  }
}

void select_picker_row(GtkTreeModel* model, GtkTreeIter* row) {
  int index;
  gtk_tree_model_get(model, row, kIndex, &index, -1);
  g_state.picked_index = index;
  close_picker();
}

void activate_picker_row(GtkTreeView* view, GtkTreePath* path,
                         GtkTreeViewColumn*, gpointer) {
  auto* model = gtk_tree_view_get_model(view);
  GtkTreeIter row;
  if (gtk_tree_model_get_iter(model, &row, path)) select_picker_row(model, &row);
}

bool is_picker_enter(guint key) {
  return key == GDK_KEY_Return || key == GDK_KEY_KP_Enter ||
         key == GDK_KEY_ISO_Enter;
}

gboolean picker_unhandled_key(GtkWidget*, GdkEventKey* event, gpointer) {
  if (event->keyval == GDK_KEY_Down &&
      gtk_window_get_focus(g_state.picker) == GTK_WIDGET(g_state.search) &&
      gtk_widget_get_visible(g_state.scroller)) {
    gtk_widget_grab_focus(GTK_WIDGET(g_state.results));
    return TRUE;
  }
  return FALSE;
}

void search_activated(GtkEntry*, gpointer) {
  g_autoptr(GdkEvent) event = gtk_get_current_event();
  if (event && event->type == GDK_KEY_PRESS && is_picker_enter(event->key.keyval)) {
    g_state.search_enter_keycode = event->key.hardware_keycode;
  }
}

gboolean clear_search_activation(GtkWidget*, GdkEventFocus*, gpointer) {
  g_state.search_enter_keycode.reset();
  return FALSE;
}

gboolean picker_key(GtkWidget*, GdkEventKey* event, gpointer) {
  const auto key = event->keyval;
  auto* focus = gtk_window_get_focus(g_state.picker);
  if (key == GDK_KEY_Escape) {
    if (event->type == GDK_KEY_RELEASE) close_picker();
    return TRUE;
  }
  if (!is_picker_enter(key)) return FALSE;
  if (focus == GTK_WIDGET(g_state.search)) {
    const bool activated = g_state.search_enter_keycode == event->hardware_keycode;
    g_state.search_enter_keycode.reset();
    // Let GtkEntry filter the press through its input method before arming
    // selection via the activate signal.
    if (event->type == GDK_KEY_PRESS || !activated) return FALSE;
  } else if (focus != GTK_WIDGET(g_state.results)) {
    return FALSE;
  }
  if (event->type == GDK_KEY_RELEASE) {
    GtkTreeIter row;
    GtkTreeModel* model;
    if (gtk_tree_selection_get_selected(
            gtk_tree_view_get_selection(g_state.results), &model, &row)) {
      select_picker_row(model, &row);
    }
  }
  return TRUE;
}

gboolean picker_activity(GtkWidget* widget, GdkEvent* event, gpointer) {
  if (!g_state.picker || !g_state.channel) return FALSE;
  const bool key_press = event->type == GDK_KEY_PRESS &&
                         widget == GTK_WIDGET(g_state.picker);
  if (key_press || event->type == GDK_BUTTON_PRESS || event->type == GDK_SCROLL) {
    fl_method_channel_invoke_method(g_state.channel, "pickerActivity", nullptr,
                                    nullptr, nullptr, nullptr);
  }
  return FALSE;
}

void show_picker(FlMethodCall* call) {
  if (!g_state.claimed || !g_state.gdk_display || g_state.picker) {
    fl_method_call_respond_error(call, "target_unavailable", nullptr, nullptr, nullptr);
    return;
  }
  auto* args = fl_method_call_get_args(call);
  auto* entries = fl_value_get_type(args) == FL_VALUE_TYPE_MAP
      ? fl_value_lookup_string(args, "entries") : nullptr;
  if (!entries || fl_value_get_type(entries) != FL_VALUE_TYPE_LIST) {
    fl_method_call_respond_error(call, "bad_args", nullptr, nullptr, nullptr);
    return;
  }
  const auto label = [args](const char* name) {
    auto* value = fl_value_lookup_string(args, name);
    return value && fl_value_get_type(value) == FL_VALUE_TYPE_STRING
        ? fl_value_get_string(value) : "";
  };
  std::vector<PickerEntry> rows;
  for (size_t i = 0; i < fl_value_get_length(entries); ++i) {
    auto* row = fl_value_get_list_value(entries, i);
    if (fl_value_get_type(row) != FL_VALUE_TYPE_LIST || fl_value_get_length(row) != 2 ||
        fl_value_get_type(fl_value_get_list_value(row, 0)) != FL_VALUE_TYPE_STRING ||
        fl_value_get_type(fl_value_get_list_value(row, 1)) != FL_VALUE_TYPE_STRING) {
      fl_method_call_respond_error(call, "bad_args", nullptr, nullptr, nullptr);
      return;
    }
    const auto* title = fl_value_get_string(fl_value_get_list_value(row, 0));
    const auto* username = fl_value_get_string(fl_value_get_list_value(row, 1));
    g_autofree gchar* folded_title = g_utf8_casefold(title, -1);
    g_autofree gchar* folded_username = g_utf8_casefold(username, -1);
    rows.push_back({title, username, folded_title, folded_username});
  }
  g_autoptr(GdkWindow) target =
      gdk_x11_window_foreign_new_for_display(g_state.gdk_display, g_state.target);
  if (!target) {
    fl_method_call_respond_error(call, "target_unavailable", nullptr, nullptr, nullptr);
    return;
  }
  GdkMonitor* monitor = gdk_display_get_monitor_at_window(g_state.gdk_display, target);
  if (!monitor) {
    fl_method_call_respond_error(call, "target_unavailable", nullptr, nullptr, nullptr);
    return;
  }
  GdkRectangle work{};
  gdk_monitor_get_workarea(monitor, &work);
  const int width = MIN(460, work.width);
  const int height = MIN(450, work.height);
  g_state.entries = std::move(rows);
  g_state.picker_call = FL_METHOD_CALL(g_object_ref(call));
  g_state.picker = GTK_WINDOW(gtk_window_new(GTK_WINDOW_TOPLEVEL));
  gtk_window_set_title(g_state.picker, label("title"));
  gtk_window_set_default_size(g_state.picker, width, height);
  gtk_window_set_resizable(g_state.picker, FALSE);
  gtk_window_set_skip_taskbar_hint(g_state.picker, TRUE);
  gtk_window_set_keep_above(g_state.picker, TRUE);
  gtk_window_set_type_hint(g_state.picker, GDK_WINDOW_TYPE_HINT_UTILITY);
  gtk_window_move(g_state.picker, work.x + (work.width - width) / 2,
                  work.y + (work.height - height) / 2);
  g_signal_connect(g_state.picker, "destroy", G_CALLBACK(picker_destroyed), nullptr);
  g_signal_connect(g_state.picker, "key-press-event", G_CALLBACK(picker_key), nullptr);
  g_signal_connect(g_state.picker, "key-release-event", G_CALLBACK(picker_key), nullptr);
  g_signal_connect_after(g_state.picker, "key-press-event",
                         G_CALLBACK(picker_unhandled_key), nullptr);
  g_signal_connect(g_state.picker, "focus-out-event",
                   G_CALLBACK(clear_search_activation), nullptr);

  GtkWidget* box = gtk_box_new(GTK_ORIENTATION_VERTICAL, 8);
  gtk_container_set_border_width(GTK_CONTAINER(box), 14);
  gtk_container_add(GTK_CONTAINER(g_state.picker), box);
  GtkWidget* hotkey = gtk_label_new(label("hotkey"));
  gtk_widget_set_halign(hotkey, GTK_ALIGN_END);
  gtk_box_pack_start(GTK_BOX(box), hotkey, FALSE, FALSE, 0);
  g_state.search = GTK_SEARCH_ENTRY(gtk_search_entry_new());
  gtk_entry_set_placeholder_text(GTK_ENTRY(g_state.search), label("search"));
  gtk_box_pack_start(GTK_BOX(box), GTK_WIDGET(g_state.search), FALSE, FALSE, 0);
  g_signal_connect(g_state.search, "changed", G_CALLBACK(filter_picker), nullptr);
  g_signal_connect(g_state.search, "activate", G_CALLBACK(search_activated), nullptr);
  g_signal_connect(g_state.search, "focus-out-event",
                   G_CALLBACK(clear_search_activation), nullptr);

  GtkListStore* store = gtk_list_store_new(kColumnCount, G_TYPE_STRING,
                                          G_TYPE_STRING, G_TYPE_INT);
  g_state.results = GTK_TREE_VIEW(gtk_tree_view_new_with_model(GTK_TREE_MODEL(store)));
  g_object_unref(store);
  gtk_tree_view_set_headers_visible(g_state.results, FALSE);
  gtk_tree_view_set_enable_search(g_state.results, FALSE);
  gtk_tree_view_set_activate_on_single_click(g_state.results, TRUE);
  const int column_width = MAX(2, width - 54);
  const int title_width = column_width * 3 / 5;
  for (const auto field : {kTitle, kUsername}) {
    auto* renderer = gtk_cell_renderer_text_new();
    g_object_set(renderer, "ellipsize", PANGO_ELLIPSIZE_END, nullptr);
    auto* column = gtk_tree_view_column_new_with_attributes(
        "", renderer, "text", field, nullptr);
    gtk_tree_view_column_set_sizing(column, GTK_TREE_VIEW_COLUMN_FIXED);
    gtk_tree_view_column_set_fixed_width(
        column, field == kTitle ? title_width : column_width - title_width);
    gtk_tree_view_column_set_expand(column, field == kUsername);
    gtk_tree_view_append_column(g_state.results, column);
  }
  g_signal_connect(g_state.results, "row-activated", G_CALLBACK(activate_picker_row), nullptr);
  g_state.scroller = gtk_scrolled_window_new(nullptr, nullptr);
  gtk_scrolled_window_set_policy(GTK_SCROLLED_WINDOW(g_state.scroller),
                                 GTK_POLICY_NEVER, GTK_POLICY_AUTOMATIC);
  gtk_container_add(GTK_CONTAINER(g_state.scroller), GTK_WIDGET(g_state.results));
  gtk_box_pack_start(GTK_BOX(box), g_state.scroller, TRUE, TRUE, 0);
  g_state.empty_label = GTK_LABEL(gtk_label_new(label("noResults")));
  gtk_box_pack_start(GTK_BOX(box), GTK_WIDGET(g_state.empty_label), TRUE, TRUE, 0);

  GtkWidget* cancel = gtk_button_new_with_label(label("cancel"));
  gtk_widget_set_halign(cancel, GTK_ALIGN_END);
  gtk_box_pack_end(GTK_BOX(box), cancel, FALSE, FALSE, 0);
  g_signal_connect_swapped(cancel, "clicked", G_CALLBACK(gtk_widget_destroy), g_state.picker);
  for (auto* widget : {GTK_WIDGET(g_state.picker), GTK_WIDGET(g_state.search),
                       GTK_WIDGET(g_state.results), g_state.scroller, cancel,
                       gtk_scrolled_window_get_vscrollbar(
                           GTK_SCROLLED_WINDOW(g_state.scroller))}) {
    gtk_widget_add_events(widget, GDK_BUTTON_PRESS_MASK | GDK_SCROLL_MASK |
                                   GDK_SMOOTH_SCROLL_MASK);
    g_signal_connect(widget, "event", G_CALLBACK(picker_activity), nullptr);
  }
  gtk_widget_show_all(box);
  filter_picker(GTK_EDITABLE(g_state.search), nullptr);
  gtk_widget_grab_focus(GTK_WIDGET(g_state.search));
  gtk_window_present_with_time(g_state.picker, g_state.hotkey_time);
}

FlMethodResponse* handle_method_call(FlMethodCall* call) {
  const gchar* name = fl_method_call_get_name(call);
  FlValue* args = fl_method_call_get_args(call);

  if (g_strcmp0(name, "setHotkey") == 0) {
    return FL_METHOD_RESPONSE(fl_method_success_response_new(
        fl_value_new_bool(g_state.event_source != 0 && set_hotkey(args))));
  }

  if (!g_state.display) {
    return FL_METHOD_RESPONSE(
        fl_method_error_response_new("unsupported", nullptr, nullptr));
  }

  if (g_strcmp0(name, "claimTarget") == 0) {
    bool claimed = !g_state.claimed && g_state.target != None &&
                   fl_value_get_type(args) == FL_VALUE_TYPE_INT &&
                   fl_value_get_int(args) == g_state.request_id;
    if (claimed) g_state.claimed = true;
    return FL_METHOD_RESPONSE(fl_method_success_response_new(fl_value_new_bool(claimed)));
  }
  if (g_strcmp0(name, "cancelPicker") == 0) {
    close_picker();
    return FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  }
  if (g_strcmp0(name, "restoreTarget") == 0) {
    restore_target();
    return FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  }
  if (g_strcmp0(name, "targetReady") == 0) {
    return FL_METHOD_RESPONSE(fl_method_success_response_new(fl_value_new_bool(target_ready())));
  }
  if (g_strcmp0(name, "endSession") == 0) {
    close_picker();
    g_state.claimed = false;
    g_state.target = None;
    return FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  }

  const bool text = g_strcmp0(name, "typeText") == 0;
  const bool key = g_strcmp0(name, "pressKey") == 0;
  if (!text && !key && g_strcmp0(name, "clearField") != 0) {
    return FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
  }
  if (!target_ready()) {
    return FL_METHOD_RESPONSE(fl_method_error_response_new("target_unavailable", nullptr, nullptr));
  }
  if ((text || key) && fl_value_get_type(args) != FL_VALUE_TYPE_STRING) {
    return FL_METHOD_RESPONSE(fl_method_error_response_new("bad_args", nullptr, nullptr));
  }
  bool sent;
  if (text) {
    const char* value = fl_value_get_string(args);
    sent = type_text(g_state.display, value, std::strlen(value));
  } else if (key) {
    sent = press_named_key(g_state.display, fl_value_get_string(args));
  } else {
    sent = clear_field(g_state.display);
  }
  if (sent) return FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  const char* error = target_ready() ? "input_failed" : "target_unavailable";
  return FL_METHOD_RESPONSE(fl_method_error_response_new(error, nullptr, nullptr));
}

void method_call_cb(FlMethodChannel*, FlMethodCall* call,
                    gpointer) {
  if (g_strcmp0(fl_method_call_get_name(call), "showPicker") == 0) {
    show_picker(call);
    return;
  }
  FlMethodResponse* response = handle_method_call(call);
  fl_method_call_respond(call, response, nullptr);
  g_object_unref(response);
}

void main_window_destroyed(GtkWidget*, gpointer) {
  close_picker();
  if (g_state.event_source) g_source_remove(g_state.event_source);
  if (g_state.display) XCloseDisplay(g_state.display);
  if (g_state.channel) {
    fl_method_channel_set_method_call_handler(g_state.channel, nullptr, nullptr,
                                             nullptr);
    g_object_unref(g_state.channel);
  }
  g_state = AutotypeState{};
}

}  // namespace

void register_autotype_channel(FlBinaryMessenger* messenger, GtkWindow* main_window) {
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  g_state.channel = fl_method_channel_new(messenger, kChannelName,
                                          FL_METHOD_CODEC(codec));

  g_state.main_window = main_window;
  g_signal_connect(main_window, "destroy", G_CALLBACK(main_window_destroyed), nullptr);
  GdkDisplay* gdk_display = gdk_display_get_default();
  if (gdk_display && GDK_IS_X11_DISPLAY(gdk_display)) {
    g_state.gdk_display = gdk_display;
    g_state.display = XOpenDisplay(gdk_display_get_name(gdk_display));
  }
  if (g_state.display) {
    g_state.root = DefaultRootWindow(g_state.display);
    g_state.active_window = XInternAtom(g_state.display, "_NET_ACTIVE_WINDOW", False);
    int event, error, major, minor;
    if (XTestQueryExtension(g_state.display, &event, &error, &major, &minor)) {
      g_state.num_lock = XkbKeysymToModifiers(g_state.display, XK_Num_Lock);
      XkbSetDetectableAutoRepeat(g_state.display, True, nullptr);
      g_state.event_source = g_timeout_add(40, poll_x_events, nullptr);
    }
  }

  fl_method_channel_set_method_call_handler(g_state.channel, method_call_cb,
                                            nullptr, nullptr);
}
