import SwiftUI
import SafariServices
import UIKit
import Combine

struct AuthorizationPage:Identifiable { let url:URL; let id=UUID() }
struct LoginSheet:UIViewControllerRepresentable {
    let url:URL
    func makeUIViewController(context:Context)->SFSafariViewController { SFSafariViewController(url:url) }
    func updateUIViewController(_ controller:SFSafariViewController,context:Context) {}
}
enum SoloPhase {case idle,waking,sharing,connecting,live,testing,stopping}
