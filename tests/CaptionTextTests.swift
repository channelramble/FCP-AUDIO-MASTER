import Foundation

@main struct CaptionTextTests {
    static func main() {
        let examples = [
            ("Come with me.", "\"Come with me.\""),
            ("I left at ten!\nDid you?", "\"I left at ten!\nDid you?\""),
            ("😊 你好吗？", "\"😊 你好吗？\""),
            ("  Don’t go.  ", "\"Don’t go.\""),
            ("\"Already quoted.\"", "\"Already quoted.\""),
            ("“Already quoted.”", "\"Already quoted.\""),
            ("\"Only the start", "\"Only the start\""),
            ("Only the end”", "\"Only the end\""),
            ("She said \"yes.\"", "\"She said \"yes.\"\""),
            ("“Go,” she said.", "\"“Go,” she said.\""),
            ("", ""), (" \n", " \n"),
        ]
        for (input, expected) in examples {
            let actual = quotedCaption(input)
            precondition(actual == expected, "\(input.debugDescription) became \(actual.debugDescription)")
            precondition(quotedCaption(actual) == expected, "Repeated edit changed \(input.debugDescription)")
        }
        precondition(captionMatchesTimelineName("Now I can\ncorrect every word.", name:"Now I can - SF Outline"))
        precondition(captionMatchesTimelineName("\"Now I can\ncorrect every word.\"", name:"\"Now I can - SF Outline"))
        precondition(!captionMatchesTimelineName("Previous phrase.", name:"Next phrase. - SF Outline"))
        print("Passed \(examples.count) caption cases, including a second pass for each.")
    }
}
