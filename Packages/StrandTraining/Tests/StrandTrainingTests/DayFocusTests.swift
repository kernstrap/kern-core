import XCTest
@testable import StrandTraining

// LOCAL PATCH 206 (not upstream): a day of Kern's week set from its focus.
final class DayFocusTests: XCTestCase {
    private var library: [TrainingExercise] {
        TrainingStarterCatalog.exercises + BundledExerciseCatalog.exercises
    }

    private func patterns(_ entries: [RoutineExercise]) -> Set<TrainingMovementPattern> {
        let byId = Dictionary(library.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return Set(entries.compactMap { byId[$0.exerciseId].flatMap(TrainingMuscleProjection.anatomy(for:))?.movementPattern })
    }

    func testTitlesReadBackAsTheirFocuses() {
        XCTAssertEqual(PlanBuilder.focuses(inTitle: "Upper A"), [.upper])
        XCTAssertEqual(PlanBuilder.focuses(inTitle: "Full body B"), [.full])
        XCTAssertEqual(PlanBuilder.focuses(inTitle: "Legs A"), [.legs])
        XCTAssertEqual(PlanBuilder.focuses(inTitle: "Heavy day"), [])
        for focuses in [[TrainingDayFocus.push, .pull], [.lower, .cardio], [.full]] {
            XCTAssertEqual(PlanBuilder.focuses(inTitle: PlanBuilder.title(for: focuses)), focuses)
        }
        XCTAssertEqual(PlanBuilder.title(for: [.pull, .push]), "Push + Pull")
    }

    func testAFocusedDayTrainsWhatItsFocusSaysAndNothingTwice() {
        let request = PlanRequest(experience: .intermediate)
        let upper = PlanBuilder.dayEntries(focuses: [.upper], request: request, exercises: library)
        XCTAssertFalse(upper.isEmpty)
        XCTAssertTrue(patterns(upper).allSatisfy(PlanBuilder.isUpper))
        XCTAssertEqual(Set(upper.map(\.exerciseId)).count, upper.count)
        let legs = PlanBuilder.dayEntries(focuses: [.legs], request: request, exercises: library)
        XCTAssertTrue(patterns(legs).allSatisfy(PlanBuilder.isLower))
        XCTAssertEqual(PlanBuilder.dayEntries(focuses: [.legs], request: request, exercises: library).map(\.exerciseId),
                       legs.map(\.exerciseId), "the same day twice")
        XCTAssertTrue(PlanBuilder.dayEntries(focuses: [.cardio], request: request, exercises: library).isEmpty)
    }

    func testAddingAFocusKeepsTheDayAndRemovingItTakesOnlyItsOwn() {
        let request = PlanRequest(experience: .intermediate, minutesPerSession: 150)
        let push = PlanBuilder.dayEntries(focuses: [.push], request: request, exercises: library)
        let both = PlanBuilder.dayEntries(focuses: [.pull], request: request, exercises: library, existing: push)
        XCTAssertEqual(Array(both.prefix(push.count)), push)
        XCTAssertGreaterThan(both.count, push.count)
        XCTAssertTrue(patterns(both).contains(.verticalPull))
        let back = PlanBuilder.dayEntries(removing: [.pull], remaining: [.push], from: both, exercises: library)
        XCTAssertEqual(back.map(\.exerciseId), push.map(\.exerciseId))
    }

    func testSuggestionsAreNewAndForTheFocus() {
        let request = PlanRequest(experience: .intermediate)
        let day = PlanBuilder.dayEntries(focuses: [.upper], request: request, exercises: library)
        let held = Set(day.map(\.exerciseId))
        let more = PlanBuilder.suggestions(for: [.upper], exercises: library, equipment: [], excluding: held, limit: 5)
        XCTAssertEqual(more.count, 5)
        XCTAssertTrue(held.isDisjoint(with: more.map(\.id)))
        XCTAssertEqual(Set(more.map(\.id)).count, more.count)
        let heldTitles = Set(library.filter { held.contains($0.id) }.map { ExerciseAnatomyCatalog.normalize($0.title) })
        XCTAssertTrue(heldTitles.isDisjoint(with: more.map { ExerciseAnatomyCatalog.normalize($0.title) }))
        let byId = Dictionary(library.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for exercise in more {
            let pattern = byId[exercise.id].flatMap(TrainingMuscleProjection.anatomy(for:))?.movementPattern
            XCTAssertTrue(pattern.map(PlanBuilder.isUpper) ?? false, exercise.title)
        }
    }
}
