import Testing
@testable import SlidePilotCore

@Suite
struct SyncMarksTests {
    @Test func eachElementComesOnceInTheOrderMarked() {
        var marks = SyncMarks<Int>()
        for number in [3, 1, 3, 2, 1] { marks.insert(number) }
        #expect(marks.first == 3)
        #expect([marks.popFirst(), marks.popFirst(), marks.popFirst(), marks.popFirst()] == [3, 1, 2, nil])
        #expect(marks.isEmpty)
    }

    @Test func anElementTakenIsMarkedAgainBehindTheOthers() {
        var marks = SyncMarks<Int>()
        marks.insert(1)
        marks.insert(2)
        #expect(marks.popFirst() == 1)
        marks.insert(1)
        #expect([marks.popFirst(), marks.popFirst(), marks.popFirst()] == [2, 1, nil])
        marks.insert(1)
        #expect(marks.first == 1)
    }
}
