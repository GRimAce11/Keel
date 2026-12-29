import Testing
@testable import KeelKit

@Suite("A .task that loads only once")
struct LoadOnceTaskTests {

    private func found(_ body: String) -> [LoadOnceTask] {
        let source = """
            struct Screen: View {
                var body: some View {
                    Text("x")
                        .task {
            \(body)
                        }
                }
            }
            """
        return SwiftSourceAnalyzer().analyze(source: source, path: "App/Screen.swift").loadOnceTasks
    }

    @Test("Creating the model under a nil check, then awaiting, is found")
    func findsTheShape() {
        let inIf = found("""
            if viewModel == nil {
                viewModel = ViewModel()
                await viewModel?.load()
            }
            """)
        #expect(inIf.map(\.property) == ["viewModel"])
        #expect(inIf.map(\.line) == [5])

        let afterGuard = found("""
            guard self.viewModel == nil else { return }
            let model = ViewModel()
            self.viewModel = model
            await model.load()
            """)
        #expect(afterGuard.map(\.property) == ["viewModel"])
    }

    @Test("An unrelated await in else, or nil written first, is still found")
    func unrelatedElse() {
        let logging = found("""
            if viewModel == nil {
                viewModel = ViewModel()
                await viewModel?.load()
            } else {
                await logger.record("seen")
            }
            """)
        #expect(logging.map(\.property) == ["viewModel"])

        let reversed = found("""
            if nil == viewModel {
                viewModel = ViewModel()
                await viewModel?.load()
            }
            """)
        #expect(reversed.map(\.property) == ["viewModel"])
    }

    @Test("A helper or async let in else loads again; a call on something else does not")
    func elseForms() {
        func shape(_ otherwise: String) -> [LoadOnceTask] {
            found("""
                if model == nil {
                    model = Model()
                    await model?.load()
                } else {
                    \(otherwise)
                }
                """)
        }
        #expect(shape("await refresh()").isEmpty)
        #expect(shape("if let existing = model { await existing.load() }").isEmpty)
        #expect(shape("let m = model\nawait m?.load()").isEmpty)
        #expect(shape("await Self.reload(model)").isEmpty)
        #expect(shape("await model?.loading.value").isEmpty)
        #expect(shape("async let again = model?.load()\n_ = await again").isEmpty)
        #expect(shape("await analytics.load()").count == 1)
        #expect(shape("await Analytics.log(screen: model?.id)").count == 1)
    }

    @Test("Returning early when the model exists is the same shape")
    func earlyReturn() {
        let found = found("""
            if viewModel != nil { return }
            viewModel = ViewModel()
            await viewModel?.load()
            """)
        #expect(found.map(\.property) == ["viewModel"])

        let reloads = self.found("""
            if viewModel != nil {
                await viewModel?.load()
                return
            }
            viewModel = ViewModel()
            await viewModel?.load()
            """)
        #expect(reloads.isEmpty)
    }

    @Test("Shapes that run the load again are left alone")
    func staysQuiet() {
        // Loads on every appearance.
        let outside = found("""
            if viewModel == nil { viewModel = ViewModel() }
            await viewModel?.load()
            """)
        #expect(outside.isEmpty)

        // Cancelled, this leaves nil behind and is tried again.
        let assignsTheResult = found("""
            if items == nil {
                items = await fetch()
                await track()
            }
            """)
        #expect(assignsTheResult.isEmpty)

        // The await belongs to another task.
        let detached = found("""
            if viewModel == nil {
                viewModel = ViewModel()
                Task { await viewModel?.load() }
            }
            """)
        #expect(detached.isEmpty)

        // The other branch loads the model that is already there.
        let loadsInElse = found("""
            if viewModel == nil {
                viewModel = ViewModel()
                await viewModel?.load()
            } else {
                await viewModel?.load()
            }
            """)
        #expect(loadsInElse.isEmpty)

        let loadsInGuard = found("""
            guard viewModel == nil else {
                await viewModel?.load()
                return
            }
            viewModel = ViewModel()
            await viewModel?.load()
            """)
        #expect(loadsInGuard.isEmpty)
    }

    @Test("A task with an id says when it runs again")
    func skipsIdentifiedTasks() {
        let source = """
            struct Screen: View {
                var body: some View {
                    Text("x").task(id: key) {
                        if model == nil {
                            model = Model()
                            await model?.load()
                        }
                    }
                }
            }
            """
        let analysis = SwiftSourceAnalyzer().analyze(source: source, path: "App/Screen.swift")
        #expect(analysis.loadOnceTasks.isEmpty)
    }
}
