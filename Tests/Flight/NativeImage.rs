// Offline only. The test script appends this module to a private source copy.
// No real device, ticket, HTTP requests or image installations.
#[cfg(test)]
mod image_tests {
    use super::*;
    const READY_SET: [&str; 3] = [
        "com.apple.coredevice.appservice",
        "com.apple.coredevice.hid.universalhidservice",
        "com.apple.accessibility.axAuditDaemon.remoteAXService",
    ];
    fn dict(entries: &[(&str, Value)]) -> Dictionary {
        entries
            .iter()
            .map(|(k, v)| (k.to_string(), v.clone()))
            .collect()
    }
    fn row(key: &str, val: Value) -> Value {
        Value::Dictionary(dict(&[(key, val)]))
    }
    fn synthetic() -> (Dictionary, Dictionary) {
        let mut m = Dictionary::new();
        for (key, _) in COMPONENTS {
            m.insert(
                key.into(),
                Value::Dictionary(dict(&[
                    ("Digest", Value::Data(vec![0x34; 48])),
                    (
                        "Info",
                        row("Personalize", Value::Boolean(key != "Cryptex1,GenericDmg")),
                    ),
                ])),
            );
        }
        let id = dict(&[
            ("Cryptex1,ChipID", "0xABCD".into()),
            ("Cryptex1,ProductClass", "0xFF".into()),
            ("Cryptex1,Type", 2u64.into()),
            ("Cryptex1,SubType", 3u64.into()),
            ("Cryptex1,UseProductClass", true.into()),
            ("Cryptex1,NonceDomain", 4u64.into()),
            ("Cryptex1,Version", "1.0".into()),
            ("Cryptex1,PreauthorizationVersion", "1.0".into()),
            ("Manifest", Value::Dictionary(m)),
        ]);
        let chip = dict(&[
            ("img4_chip_cpro", true.into()),
            ("img4_chip_ecid", 2u64.into()),
            ("img4_chip_chip", 3u64.into()),
            ("not-needed", "unrelated".into()),
        ]);
        (id, chip)
    }

    #[test]
    fn service_set_requires_real_ax_and_hid() {
        assert!(ready(|n| READY_SET.contains(&n)));
        for missing in READY_SET {
            assert!(!ready(|n| n != missing));
        }
        assert!(!ready(|n| {
            n == "com.apple.accessibility.axAuditDaemon.remoteserver.shim.remote"
        }));
    }
    #[test]
    fn explicit_readiness_codes_and_install_gate() {
        use Readiness::*;
        let expected = [
            (Ready, 1, None),
            (Absent, 2, Some(InstallDecision::Proceed)),
            (Present, 3, Some(InstallDecision::AlreadyPresent)),
            (CryptexUnavailable, 4, None),
            (NoMounter, 5, None),
            (MounterUnavailable, 6, None),
            (PartialServices, 7, None),
            (DeveloperModeDisabled, 8, None),
            (DeveloperModeUnknown, 9, None),
        ];
        for (state, code, decision) in expected {
            assert_eq!(state as i32, code);
            assert_eq!(state.installation(), decision);
        }
    }
    #[test]
    fn absence_must_be_explicit() {
        let list = |rows| row("remote-cryptex-array", Value::Array(rows));
        let image = |name: &str| row("remote-cryptex-identifier", name.into());
        assert_eq!(installed(&list(vec![])), Some(false));
        assert_eq!(
            installed(&list(vec![image("unrelated"), image(DDI)])),
            Some(true)
        );
        assert_eq!(installed(&list(vec![image("unrelated")])), Some(false));
        for bad in [
            Value::Array(vec![]),
            Value::Dictionary(Dictionary::new()),
            row("remote-cryptex-array", false.into()),
            row("argv", list(vec![])),
            list(vec![image(" ")]),
            list(vec![image("com.apple.MobileAsset.DDI ")]),
            list(vec![image(DDI), Value::Boolean(false)]),
            list(vec![row("missing", 42u64.into())]),
        ] {
            assert_eq!(installed(&bad), None);
        }
    }
    #[test]
    fn preserve_legacy_mounts() {
        assert_eq!(mounted(&[]), Some(false));
        for kind in ["Developer", "Personalized"] {
            assert_eq!(mounted(&[row("DiskImageType", kind.into())]), Some(true));
        }
        let d = dict(&[
            ("DiskImageType", "another".into()),
            ("MountPath", "/System/Developer/".into()),
        ]);
        assert_eq!(mounted(&[Value::Dictionary(d)]), Some(true));
        assert_eq!(mounted(&[Value::Boolean(false)]), None);
        assert_eq!(mounted(&[row("Unknown", "missing".into())]), None);
        assert_eq!(mounted(&[row("DiskImageType", " Personalized".into())]), None);
    }
    #[test]
    fn renders_pinned_request_fields_only() {
        let (id, chip) = synthetic();
        let req = request_xml(&id, &chip, &[0x91; 32]).unwrap();
        let doc: Dictionary = plist::from_bytes(&req).unwrap();
        assert_eq!(doc.len(), 19);
        assert_eq!(doc["@Cryptex1,Ticket"].as_boolean(), Some(true));
        assert_eq!(doc["Cryptex1,UDID"].as_data().unwrap().len(), 16);
        assert_eq!(doc["Cryptex1,Nonce"].as_data().unwrap(), &[0x91; 32]);
        assert_eq!(doc["Cryptex1,ChipID"].as_unsigned_integer(), Some(0xabcd));
        assert_eq!(
            doc["Cryptex1,ProductClass"].as_unsigned_integer(),
            Some(255)
        );
        assert!(!doc.contains_key("Cryptex1,GenericDmg"));
        for (key, _) in &COMPONENTS[1..] {
            assert_eq!(
                doc[key].as_dictionary().unwrap()["Digest"]
                    .as_data()
                    .unwrap(),
                &[0x34; 48]
            );
        }
        assert!(!String::from_utf8(req).unwrap().contains("unrelated"));
    }
    #[test]
    fn invalid_request_rejected() {
        let (mut id, chip) = synthetic();
        assert!(request_xml(&id, &chip, &[]).is_none());
        assert!(request_xml(&id, &chip, &[1; 4097]).is_none());
        assert!(request_xml(&id, &Dictionary::new(), &[1; 32]).is_none());
        id.remove("Cryptex1,ChipID");
        assert!(request_xml(&id, &chip, &[1; 32]).is_none());
    }
    #[test]
    fn install_uses_distinct_persistence_and_nonce_defaults() {
        let r = CryptexInstallRequest::new(
            vec![1],
            vec![2; 2],
            vec![3; 3],
            vec![4; 4],
            vec![5; 5],
            XpcDict::new(),
        );
        let msg = install_header(&r);
        assert_eq!(msg["routine"], Xpc::String("install".into()));
        let Xpc::Dictionary(argv) = &msg["argv"] else {
            panic!("no arguments")
        };
        assert_eq!(argv["persistence"], Xpc::UInt64(2));
        assert_eq!(argv["nonce-persistence"], Xpc::UInt64(1));
        for (n, name) in ["image", "trustcache", "im4m", "info", "volumehash"]
            .iter()
            .enumerate()
        {
            let Xpc::FileTransfer { msg_id, data } = &argv[*name] else {
                panic!("missing file metadata")
            };
            assert_eq!(*msg_id, n as u64 + 1);
            let Xpc::Dictionary(data) = &**data else {
                panic!("no length")
            };
            assert_eq!(data["s"], Xpc::UInt64(n as u64 + 1));
        }
        assert!(succeeded(&row("error", 0u64.into())));
        assert!(!succeeded(&row("error", 1u64.into())));
        assert!(!succeeded(&row("error", "success".into())));
        assert!(!succeeded(&Value::Dictionary(dict(&[
            ("error", 0u64.into()),
            ("cferr", true.into())
        ]))));
    }
    #[test]
    fn null_inputs_are_safe() {
        let mut len = 99;
        let mut out = ptr::dangling_mut();
        unsafe {
            assert_eq!(flight_image_probe(ptr::null_mut()), 0);
            assert_eq!(flight_image_installed(ptr::null_mut()), 0);
            assert_eq!(
                flight_image_request(ptr::null_mut(), ptr::null(), &mut out, &mut len),
                0
            );
            assert!(out.is_null() && len == 0);
            flight_image_free(out, len);
            assert_eq!(
                flight_image_install(ptr::null_mut(), ptr::null(), ptr::null(), 0),
                0
            );
        }
    }
    #[test]
    fn refuse_unknown_manifest_and_symlink() {
        let root = PathBuf::from(std::env::var_os("FLIGHT_SCRATCH").unwrap());
        let file = root.join("BuildManifest.plist");
        fs::write(&file, b"wrong manifest").unwrap();
        assert!(assets(&root).is_none());
        assert!(read_file(&root, "BuildManifest.plist", 9).is_none());
        std::os::unix::fs::symlink(&file, root.join("other")).unwrap();
        assert!(read_file(&root, "other", 1000).is_none());
    }

    #[test]
    #[ignore]
    fn validated_download_synthetic_identity() {
        let p = PathBuf::from(std::env::var_os("FLIGHT_TEST_ASSETS").unwrap());
        let a = assets(&p).unwrap();
        let (_, chip) = synthetic();
        let xml = request_xml(&a.build_identity, &chip, &[0x34; 48]).unwrap();
        let doc: Dictionary = plist::from_bytes(&xml).unwrap();
        assert_eq!(doc.len(), 19);
        assert_eq!(a.nonce_domain().unwrap(), 4u64);
        let scratch = PathBuf::from(std::env::var_os("FLIGHT_SCRATCH").unwrap());
        fs::copy(
            p.join("BuildManifest.plist"),
            scratch.join("BuildManifest.plist"),
        )
        .unwrap();
        for (_, name) in COMPONENTS {
            fs::copy(p.join(name), scratch.join(name)).unwrap();
        }
        assert!(assets(&scratch).is_some());
        fs::write(scratch.join(COMPONENTS[3].1), b"altered").unwrap();
        assert!(assets(&scratch).is_none());
    }
}
