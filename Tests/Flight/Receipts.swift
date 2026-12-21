import Foundation

@main struct ReceiptTests {
    static func main() {
        let cases:[(String?,TapReceipt)]=[
            (#"{"ok":true,"ms":57,"reconnected":false}"#,.accepted),
            (#"{"ok":true,"ms":102,"reconnected":true}"#,.accepted),
            (#"{"ok":false,"invalid":true,"error":"invalid point"}"#,.failed),
            (#"{"ok":false,"error":"stopped: cancelled"}"#,.failed),
            (#"{"ok":false}"#,.failed),
            (#"{"ok":true,"error":"unexpected"}"#,.unreadable),
            (#"{"ok":true,"invalid":true}"#,.unreadable),
            (#"{"ok":"true"}"#,.unreadable), (#"{"ok":1}"#,.unreadable),
            ("{}",.unreadable),("null",.unreadable),("not JSON",.unreadable),
            ("",.unreadable),(nil,.unreadable),(String(repeating:" ",count:8193),.unreadable)
        ]
        for (value,expected) in cases {
            var releases=0
            let message=value.flatMap{strdup($0)}
            let receipt=TapReceipt.consume(message){p in
                precondition(p==message)
                releases+=1
                free(p)
            }
            precondition(receipt==expected)
            precondition(releases==(value == nil ? 0:1))
            precondition(!receipt.verified(touched:false,elapsed:0.1))
            precondition(!receipt.verified(touched:true,elapsed:6))
            precondition(!receipt.verified(touched:true,elapsed:-1))
            precondition(!receipt.verified(touched:true,elapsed:.nan))
            precondition(receipt.verified(touched:true,elapsed:0.1)==(expected == .accepted))
        }
        print("Passed 15 native reply cases, including ownership, actual touch and timing checks.")
    }
}
