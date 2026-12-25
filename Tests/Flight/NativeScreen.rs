
#[cfg(test)]
mod screen_tests {
    use super::*;
    use plist::{Dictionary, Value};

    fn display(id: i64, size: (f64, f64), active: bool, turned: &str) -> Dictionary {
        let mut d = Dictionary::new();
        d.insert("displayId".into(), id.into());
        d.insert("uniqueId".into(), format!("screen-{id}").into());
        d.insert("primary".into(), (id == 1).into());
        d.insert("active".into(), active.into());
        d.insert("external".into(), false.into());
        d.insert("nativeSize".into(), Value::Array(vec![size.0.into(), size.1.into()]));
        d.insert("nativeOrientation".into(), "rot0".into());
        d.insert("currentOrientation".into(), turned.into());
        d
    }
    fn said(displays: Vec<Dictionary>) -> Value {
        let mut d = Dictionary::new();
        d.insert("displays".into(), Value::Array(displays.into_iter().map(Value::Dictionary).collect()));
        Value::Dictionary(d)
    }
    /// The extra displays an iPhone Duo lists beside its own two.
    fn others() -> Vec<Dictionary> {
        let mut tv = display(3, (1920.0, 1080.0), true, "rot0");
        tv.insert("external".into(), true.into());
        let mut air = display(4, (1408.0, 2048.0), true, "rot0");
        air.insert("type".into(), "wireless".into());
        vec![tv, air]
    }
    fn duo(open: bool, turned: &str) -> Value {
        let mut all = vec![
            display(1, (1398.0, 2034.0), !open, "rot0"),
            display(2, (1878.0, 2670.0), open, turned),
        ];
        all.extend(others());
        said(all)
    }

    #[test]
    fn a_duo_shows_the_screen_in_use() {
        assert_eq!(pose(&duo(false, "rot0")), Some(Pose { id: 1, width: 1398, height: 2034, turn: 0, screens: 2 }));
        for (turned, turn) in [("rot0", 0), ("rot90", 1), ("rot180", 2), ("rot270", 3), ("sideways", 0)] {
            assert_eq!(pose(&duo(true, turned)), Some(Pose { id: 2, width: 1878, height: 2670, turn, screens: 2 }), "{turned}");
        }
        // Even if a wireless/virtual screen-sharing display appears first and active without nativeSize, integrated screen wins.
        let mut virtual_first = others();
        virtual_first[1].remove("nativeSize");
        virtual_first.push(display(1, (1398.0, 2034.0), false, "rot0"));
        virtual_first.push(display(2, (1878.0, 2670.0), true, "rot270"));
        assert_eq!(pose(&said(virtual_first)), Some(Pose { id: 2, width: 1878, height: 2670, turn: 3, screens: 2 }));
    }
    #[test]
    fn other_phones_have_one_screen() {
        let mut one = display(1, (1206.0, 2622.0), true, "rot0");
        one.remove("displayId");
        one.remove("external");
        let mut all = vec![one];
        all.extend(others());
        assert_eq!(pose(&said(all)), Some(Pose { id: 1, width: 1206, height: 2622, turn: 0, screens: 1 }));
    }
    #[test]
    fn a_panel_mounted_turned_counts() {
        let mut d = display(2, (1878.0, 2670.0), true, "rot270");
        d.insert("nativeOrientation".into(), "rot90".into());
        assert_eq!(pose(&said(vec![d])).unwrap().turn, 0);
    }
    #[test]
    fn nothing_useful_is_no_screen() {
        assert_eq!(pose(&said(vec![])), None);
        assert_eq!(pose(&Value::String("no".into())), None);
        let mut d = display(1, (1398.0, 2034.0), true, "rot0");
        d.remove("nativeSize");
        assert_eq!(pose(&said(vec![d])), None);
        assert!(!unsafe { flight_screen_read(std::ptr::null_mut(), 100) }.is_null());
    }
}
