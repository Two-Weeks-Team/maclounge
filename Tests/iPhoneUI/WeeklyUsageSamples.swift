import Foundation

// Original synthetic C8 replies. The format is a separate test input.
enum WeeklyUsageSamples {
    static let v1 = #"{"asOfUTC":1894060800,"fromUTC":1893456000,"observed":{"mature24h":2,"movedBytes":1600,"moves":2},"spent":{"regeneratedProposals":2},"untilUTC":1894060800,"version":1}"#
    static let complete = #"{"asOfUTC":1894060800,"fromUTC":1893456000,"observed":{"answeredProposals":3,"confirmedChoices":3,"mature24h":2,"movedBytes":1600,"moves":2},"spent":{"badProposalsObserved":4,"iphoneSeconds":17,"regeneratedProposals":2,"rejectedProposals":2},"untilUTC":1894060800,"version":2}"#
    static let overlap = #"{"asOfUTC":1894060800,"fromUTC":1893456000,"observed":{"answeredProposals":3,"confirmedChoices":3,"mature24h":2,"movedBytes":1600,"moves":2},"spent":{"badProposalsObserved":3,"regeneratedProposals":2,"rejectedProposals":2},"untilUTC":1894060800,"version":2}"#
    static let unlinked = #"{"asOfUTC":1894060800,"fromUTC":1893456000,"observed":{"answeredProposals":3,"confirmedChoices":3,"mature24h":2,"movedBytes":1600,"moves":2},"spent":{"iphoneSeconds":17,"regeneratedProposals":2,"rejectedProposals":2},"untilUTC":1894060800,"version":2}"#
    static let noChoices = #"{"asOfUTC":1894060800,"fromUTC":1893456000,"observed":{"mature24h":2,"movedBytes":1600,"moves":2},"spent":{"regeneratedProposals":2},"untilUTC":1894060800,"version":2}"#
    static let zeroTime = #"{"asOfUTC":1894060800,"fromUTC":1893456000,"observed":{"answeredProposals":1,"confirmedChoices":1},"spent":{"iphoneSeconds":0,"rejectedProposals":1},"untilUTC":1894060800,"version":2}"#
    static let zeroCount = #"{"asOfUTC":1894060800,"fromUTC":1893456000,"observed":{"answeredProposals":3,"confirmedChoices":3,"mature24h":2,"movedBytes":1600,"moves":2},"spent":{"badProposalsObserved":0,"iphoneSeconds":17,"regeneratedProposals":0,"rejectedProposals":0},"untilUTC":1894060800,"version":2}"#
    static let noInterval = #"{"asOfUTC":1894060800,"fromUTC":1893456000,"observed":{"answeredProposals":3,"confirmedChoices":3},"spent":{"rejectedProposals":2},"untilUTC":1894060800,"version":2}"#
    static let withModel = #"{"asOfUTC":1894060800,"fromUTC":1893456000,"observed":{"answeredProposals":3,"confirmedChoices":3},"spent":{"iphoneSeconds":17,"modelInputBytes":250,"modelRequests":1,"rejectedProposals":2},"untilUTC":1894060800,"version":2}"#

    // Add one synthetic result only to exercise the two-column layout.
    static var mixed: String {
        complete.replacingOccurrences(of: #""fromUTC":"#, with: #""earned":{"citingProposals":1},"fromUTC":"#)
            .replacingOccurrences(of: #""confirmedChoices":"#, with: #""checkedProposals":1,"confirmedChoices":"#)
    }
}
