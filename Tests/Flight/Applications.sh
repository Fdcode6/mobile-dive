#!/bin/bash
# Exercise the exact resolver on synthetic dictionaries. No live phone, app records or account.
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d "${TMPDIR:-/tmp}/flight-names.XXXXXXXX")
trap 'rm -r "$work"' EXIT
mkdir -p "$work/src"
cat >"$work/Cargo.toml" <<'TOML'
[package]
name = "flight-names-check"
version = "0.0.1"
edition = "2021"
[dependencies]
plist = "1"
TOML
cp iOS/Vendor/Context/DiveFlight.lock "$work/Cargo.lock"
sed -n '/^use plist::Value;/,/^\/\/\/ The session/{ /^\/\/\/ The session/!p; }' iOS/Native/Names.rs >"$work/src/lib.rs"
cat >>"$work/src/lib.rs" <<'RS'
#[cfg(test)]
mod tests {
    use super::*;
    fn record(id:&str,label:&str,kind:&str)->Value{
        let mut dict=plist::Dictionary::new();
        for (k,v) in [("CFBundleIdentifier",id),("CFBundleDisplayName",label),("ApplicationType",kind),("CFBundlePackageType","APPL")]{
            dict.insert(k.to_string(),Value::String(v.to_string()));
        }
        Value::Dictionary(dict)
    }
    #[test] fn exact_name_for_system_and_user(){
        for kind in ["User","System"]{
            let a=record("sample.tides","Tide Guide",kind);
            assert_eq!(resolve(&listed(vec![a.clone()]),"  TIDE   guide ").as_deref(),Some("sample.tides"));
            for query in ["tid","Guide","","sample.tides","Tide Guides"]{ assert_eq!(resolve(&listed(vec![a.clone()]),query),None); }
        }
    }
    #[test] fn no_guess_for_duplicate_names(){
        let a=record("first.charts","Charts","User");
        let b=record("second.charts","Charts","System");
        assert_eq!(resolve(&listed(vec![a,b]),"Charts"),None);
    }
    #[test] fn skip_hidden_apps_and_app_clips(){
        for (k,v) in [("IsHidden",Value::Boolean(true)),("IsAppClip",Value::Boolean(true)),
           ("SBAppTags",Value::Array(vec![Value::String("hidden".into())])),
           ("CFBundlePackageType",Value::String("XPC!".into())),
           ("ApplicationType",Value::String("Internal".into()))]{
            let mut a=record("sample.tides","Tide Guide","User");
            a.as_dictionary_mut().unwrap().insert(k.into(),v);
            assert!(resolve(&listed(vec![a]),"Tide Guide").is_none());
        }
    }
    #[test] fn a_process_belongs_to_one_app_or_the_home_screen(){
        let at=|id:&str,label:&str,path:&str|{
            let mut row=record(id,label,"User");
            row.as_dictionary_mut().unwrap().insert("Path".into(),Value::String(path.into()));
            row
        };
        let apps=listed(vec![at("a.tides","Tides","/private/var/containers/Bundle/Application/A1/Tides.app"),
                             at("a.maps","Maps","/Applications/Maps.app"),record("a.none","None","User")]);
        let app=|id:&str|Some(Place::App(id.into()));
        assert_eq!(place(&apps,"/private/var/containers/Bundle/Application/A1/Tides.app/Tides"),app("a.tides"));
        assert_eq!(place(&apps,"/var/containers/Bundle/Application/A1/Tides.app/PlugIns/Share.appex/Share"),app("a.tides"));
        assert_eq!(place(&apps,"/private/Applications/Maps.app/Maps"),app("a.maps"));
        assert_eq!(place(&apps,"/System/Library/CoreServices/SpringBoard.app/SpringBoard"),Some(Place::Home));
        assert_eq!(display_for_place(&apps,&Place::Home).as_deref(),Some("__HOME__"));
        assert_eq!(display_for_place(&apps,&Place::App("a.tides".into())).as_deref(),Some("Tides"));
        for other in ["/private/var/containers/Bundle/Application/A1/Tides.app2/X","/usr/libexec/backboardd",""] {assert_eq!(place(&apps,other),None);}
    }
    #[test] fn missing_and_malformed_rows(){
        let bad=vec![Value::String("not an app".into()),Value::Dictionary(plist::Dictionary::new()),record("","Calendar","System")];
        assert!(resolve(&listed(bad),"Calendar").is_none());
    }
}
RS
cd "$work"; cargo test --offline --lib
