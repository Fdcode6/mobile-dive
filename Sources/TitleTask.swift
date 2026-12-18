import AppKit

// Keep this path independent of the reply window, global shortcuts and screen capture.
func titleTask(_ request: TitleRequest, _ options: Options, _ session: Session, _ store: TitleStore)
  throws -> TitleReply
{
  let demo = options.demo ? DemoCard() : nil
  defer { demo?.hide() }
  let task =
    demo == nil
    ? options.task
    : "Read the Skydive Check card. Solve its multiplication. Return digits only. Leave all apps untouched."
  let instructions = request.instructions(task)
  let previous = NSWorkspace.shared.frontmostApplication
  var completed = false
  defer {
    // Leave uncertain submissions running. A later retry could duplicate work.
    if !session.sent {
      session.finish(cancel: true)
    } else if completed, session.requested, !options.keepOpen,
      waitFor(1.5, every: 0.08, { session.idle() && session.item("Hide Composer") != nil }),
      let f = session.field(), value(f) == "", session.idle()
    {
      if session.press("Hide Composer") {
        waitFor(2.5, every: 0.06, cleanup: true) {
          session.launcher() == nil && session.item("Show Composer") != nil
        }
      }
    }
    console.stage("Finished")
  }

  try session.prepare(instructions, preferWarm: true, noActivate: options.noActivate)
  try store.verify()
  let deadline = now() + options.timeout
  demo?.show()
  try session.submit()
  // If the CLI had to activate Skydive, give the target back its place before
  // work begins. Never displace a third app the user has switched to.
  if !options.noActivate, let previous, previous != session.sky,
    session.sky.isActive, !previous.isTerminated
  {
    _ = previous.activate(options: [])
  }

  var doneAt: Double?
  while now() < deadline {
    try checkInterrupt()
    if session.sky.isTerminated {
      throw Failure("Skydive exited. Inspect the task before retrying.", 69)
    }
    let title: String?
    do {
      title = try store.completedTitle(prompt: session.prompt)
    } catch let error as Failure where error.kind == "reply_too_large" {
      throw error
    } catch {
      throw Failure(
        "Cannot verify the submitted task record. Check Skydive before retrying.", 2,
        "title_unconfirmed")
    }
    if let title {
      if let reply = request.parse(title) {
        completed = true
        if let demo, !reply.blocked {
          let rendered = try Answer(reply.answer, format: reply.lines ? .lines : .text)
          guard rendered.text == demo.expected else {
            throw Failure("The demo expected \(demo.expected). Check the displayed calculation.", 3)
          }
        }
        console.stage("Received")
        return reply
      }
      // A completed state can be committed before its final title.
      if let doneAt, now() - doneAt > 1 {
        throw Failure(
          "Task finished without a complete marked title. Inspect the outcome before retrying.", 2,
          "title_unconfirmed")
      }
      if doneAt == nil { doneAt = now() }
    }
    pauseFor(0.10)
  }
  throw Failure(
    "Timed out waiting for the task title. Skydive may still be working. Check before retrying.", 2,
    "timeout")
}

/// This is the only point at which automatic transport selection may fall back.
func preferredStore(_ options: Options, open: () throws -> TitleStore) throws -> TitleStore? {
  if options.usesWindow { return nil }
  do {
    return try open()
  } catch {
    if options.needsTitle { throw error }
    console.fallback = "title_store"
    return nil
  }
}
