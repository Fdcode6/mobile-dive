// Offline only. The test script appends this module to a private source copy.
// Every listener here is a stand-in on this computer's loopback address.
#[cfg(test)]
mod reach_tests {
    use super::*;
    use tokio::{
        io::{AsyncReadExt, AsyncWriteExt},
        net::TcpListener,
    };

    const HERE: Ipv4Addr = Ipv4Addr::LOCALHOST;
    const QUICK: Limits = Limits {
        dial: Duration::from_millis(400),
        greeting: Duration::from_millis(300),
        verify: Duration::from_millis(300),
        listener: Duration::from_millis(300),
        tunnel: Duration::from_millis(300),
        services: Duration::from_millis(300),
    };
    const PATIENCE: (Duration, Duration) = (Duration::from_millis(400), Duration::from_millis(300));

    #[derive(Clone, Copy)]
    enum Peer {
        Silent,
        Hangup,
        Garbage,
        Greets,
        GreetsThenHangsUp,
    }
    /// Returns the stand-in's port. It serves until the runtime ends.
    async fn stand_in(peer: Peer) -> u16 {
        let listener = TcpListener::bind((HERE, 0)).await.unwrap();
        let port = listener.local_addr().unwrap().port();
        tokio::spawn(async move {
            while let Ok((mut stream, _)) = listener.accept().await {
                tokio::spawn(async move {
                    let mut buffer = [0u8; 2048];
                    match peer {
                        Peer::Hangup => return,
                        Peer::Garbage => {
                            let _ = stream.write_all(b"HTTP/1.1 400 Bad Request\r\n\r\n").await;
                        }
                        Peer::Greets | Peer::GreetsThenHangsUp => {
                            let n = stream.read(&mut buffer).await.unwrap_or(0);
                            assert!(buffer[..n].starts_with(b"RPPairing"));
                            // The greeting must not carry anything about the pairing.
                            let text = String::from_utf8_lossy(&buffer[11..n]).to_string();
                            assert!(text.contains("attemptPairVerify") && !text.contains("identifier"));
                            let body = br#"{"message":{"plain":{"_0":{"response":{"_1":{"handshake":{"_0":{}}}}}}},"originatedBy":"device","sequenceNumber":0}"#;
                            let mut frame = b"RPPairing".to_vec();
                            frame.extend_from_slice(&(body.len() as u16).to_be_bytes());
                            frame.extend_from_slice(body);
                            let _ = stream.write_all(&frame).await;
                            if matches!(peer, Peer::GreetsThenHangsUp) {
                                let _ = stream.read(&mut buffer).await;
                                return;
                            }
                        }
                        Peer::Silent => {}
                    }
                    while matches!(stream.read(&mut buffer).await, Ok(n) if n > 0) {}
                });
            }
        });
        port
    }
    async fn closed_port() -> u16 {
        TcpListener::bind((HERE, 0)).await.unwrap().local_addr().unwrap().port()
    }
    fn record() -> Vec<u8> {
        let bytes = RpPairingFile::generate("test").to_bytes();
        let mut fields: plist::Dictionary = plist::from_bytes(&bytes).unwrap();
        let key = fields.get("public_key").unwrap().clone();
        fields.insert("peer_public_key".into(), key);
        let mut out = Vec::new();
        plist::to_writer_xml(&mut out, &fields).unwrap();
        assert!(RpPairingFile::from_bytes(&out).unwrap().peer_public_key.is_some());
        out
    }
    fn run<T>(work: impl Future<Output = T>) -> T {
        tokio::runtime::Builder::new_current_thread().enable_all().build().unwrap().block_on(work)
    }
    const NO_FLAG: Flag = Flag(0);

    #[test]
    fn a_failure_names_its_step_and_cause() {
        run(async {
            let file = record();
            for (peer, stage, cause) in [
                (Peer::Silent, stage::GREETING, cause::TIMEOUT),
                (Peer::Hangup, stage::GREETING, cause::CLOSED),
                (Peer::Greets, stage::VERIFY, cause::TIMEOUT),
                (Peer::GreetsThenHangsUp, stage::VERIFY, cause::CLOSED),
            ] {
                let port = stand_in(peer).await;
                let r = open(HERE, port, &file, NO_FLAG, QUICK).await.err().unwrap();
                assert_eq!((r.stage, r.cause), (stage, cause));
                assert!(r.total_ms < 1500 && r.stage_ms <= r.total_ms);
            }
            let port = stand_in(Peer::Garbage).await;
            let r = open(HERE, port, &file, NO_FLAG, QUICK).await.err().unwrap();
            assert_eq!(r.stage, stage::GREETING);
            let r = open(HERE, closed_port().await, &file, NO_FLAG, QUICK).await.err().unwrap();
            assert_eq!((r.stage, r.cause), (stage::DIAL, cause::REFUSED));
        });
    }

    #[test]
    fn a_record_without_the_phones_key_never_dials() {
        run(async {
            let bare = RpPairingFile::generate("test").to_bytes();
            for file in [bare.as_slice(), b"not a pairing"] {
                let port = stand_in(Peer::Greets).await;
                let r = open(HERE, port, file, NO_FLAG, QUICK).await.err().unwrap();
                assert_eq!((r.stage, r.cause), (stage::PAIRING, cause::REJECTED));
            }
        });
    }

    #[test]
    fn cancelling_ends_a_silent_wait_at_once() {
        run(async {
            let raised = AtomicBool::new(false);
            let flag = Flag(ptr::from_ref(&raised) as usize);
            let port = stand_in(Peer::Silent).await;
            let slow = Limits { greeting: Duration::from_secs(30), ..QUICK };
            let file = record();
            let began = Instant::now();
            let stop = async {
                tokio::time::sleep(Duration::from_millis(120)).await;
                raised.store(true, Ordering::Relaxed);
                std::future::pending::<Option<FlightReach>>().await
            };
            let r = futures_lite::future::or(async { open(HERE, port, &file, flag, slow).await.err() }, stop).await.unwrap();
            assert_eq!((r.stage, r.cause), (stage::GREETING, cause::CANCELLED));
            assert!(began.elapsed() < Duration::from_millis(900));
        });
    }

    #[test]
    fn the_search_passes_other_listeners_and_finds_the_service() {
        run(async {
            let mut ports = vec![closed_port().await, stand_in(Peer::Silent).await, stand_in(Peer::Hangup).await];
            ports.extend([stand_in(Peer::Garbage).await, stand_in(Peer::Greets).await]);
            let service = *ports.last().unwrap();
            let (found, stats) = sweep(HERE, ports.into_iter(), NO_FLAG, Duration::from_secs(5), PATIENCE).await;
            assert_eq!(found, Some(service));
            assert!(stats.tried >= 1 && stats.tried <= 5);
        });
    }

    #[test]
    fn the_search_ends_when_nothing_fits() {
        run(async {
            let ports = vec![closed_port().await, stand_in(Peer::Silent).await];
            let (found, stats) = sweep(HERE, ports.into_iter(), NO_FLAG, Duration::from_secs(5), PATIENCE).await;
            assert_eq!((found, stats.tried, stats.silent), (None, 2, 1));
            // One listener answering for every port means another route owns the address.
            let port = stand_in(Peer::Hangup).await;
            let (found, stats) =
                sweep(HERE, std::iter::repeat_n(port, 5000), NO_FLAG, Duration::from_secs(9), PATIENCE).await;
            assert!(found.is_none() && stats.silent == 49 && stats.tried == 49);
            let raised = AtomicBool::new(true);
            let flag = Flag(ptr::from_ref(&raised) as usize);
            let (found, stats) = sweep(HERE, std::iter::repeat_n(port, 50), flag, Duration::from_secs(5), PATIENCE).await;
            assert!(found.is_none() && stats.tried == 0);
            let (found, _) = sweep(HERE, std::iter::repeat_n(port, 50), NO_FLAG, Duration::ZERO, PATIENCE).await;
            assert!(found.is_none());
        });
    }

    #[test]
    fn the_boundary_rejects_bad_arguments() {
        let mut out = FlightReach::default();
        for (port, bytes, len) in [(49152, ptr::null(), 4), (49152, [1u8; 4].as_ptr(), 0), (443, [1u8; 4].as_ptr(), 4)] {
            assert!(unsafe { flight_reach_open(port, bytes, len, ptr::null(), &mut out) }.is_null());
            assert_eq!((out.stage, out.cause), (0, cause::INTERNAL));
        }
        let bad = b"nonsense";
        assert!(unsafe { flight_reach_open(49152, bad.as_ptr(), bad.len(), ptr::null(), &mut out) }.is_null());
        assert_eq!((out.stage, out.cause), (stage::PAIRING, cause::REJECTED));
        assert!(unsafe { flight_reach_open(49152, bad.as_ptr(), bad.len(), ptr::null(), ptr::null_mut()) }.is_null());
        let raised = 1u8;
        let mut stats = FlightSweep::default();
        assert_eq!(unsafe { flight_reach_sweep(ptr::null(), 0, 1000, &raised, &mut stats) }, 0);
        assert_eq!(stats.tried, 0);
    }

    #[test]
    fn error_kinds_keep_their_meaning() {
        use std::io::Error;
        for (code, expected) in [(61, cause::REFUSED), (60, cause::TIMEOUT), (54, cause::CLOSED), (32, cause::CLOSED),
            (51, cause::UNREACHABLE), (65, cause::UNREACHABLE), (1, cause::DENIED), (24, cause::SOCKETS), (55, cause::SOCKETS)] {
            assert_eq!(socket_cause(&Error::from_raw_os_error(code)), expected, "{code}");
        }
        assert_eq!(service_cause(&IdeviceError::RemotePairing(RemotePairingError::PairVerifyFailed)), cause::REJECTED);
        assert_eq!(service_cause(&IdeviceError::RemotePairing(RemotePairingError::PeerNotVerified("x"))), cause::IDENTITY);
        assert_eq!(service_cause(&IdeviceError::DeveloperModeNotEnabled), cause::DEVELOPER_MODE);
        assert_eq!(service_cause(&IdeviceError::Timeout), cause::TIMEOUT);
    }
}
