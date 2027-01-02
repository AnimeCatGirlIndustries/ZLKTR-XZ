//! The deck's screen: the unit's, with as many tabs as this program's menu has. The one instance
//! the program builds its frames with and hit-tests against.
pub const scene = @import("devices").screen.Of(@import("config").screen.menu_tabs);
