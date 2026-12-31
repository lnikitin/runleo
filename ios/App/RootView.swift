import AsterleoCore
import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router

    var body: some View {
        switch model.stage {
        // The next user starts with My Day.
        case .signIn: SignInScreen().onAppear { (router.tab, router.lists, router.task) = (.myDay, [], nil) }
        case .saveCode(let keys): CodeScreen(keys: keys, first: true)
        case .enterCode: EnterCodeScreen()
        case .firstSync: FirstSync()
        case .ready: MainTabs()
        }
    }
}

private struct MainTabs: View {
    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router

    var body: some View {
        @Bindable var router = router
        TabView(selection: $router.tab) {
            Tab(tr("My Day"), systemImage: "sun.max.fill", value: AppTab.myDay) {
                NavigationStack { TaskListScreen(view: .myDay) }
            }
            // The user can hide the plans in the settings, like the other smart lists.
            if !model.db.hides(.planned) {
                Tab(tr("Plans"), systemImage: "calendar", value: AppTab.plans) {
                    NavigationStack { PlansScreen() }
                }
            }
            Tab(tr("Lists"), systemImage: "list.bullet", value: AppTab.lists) {
                NavigationStack(path: $router.lists) {
                    ListsScreen().navigationDestination(for: ViewRef.self) { TaskListScreen(view: $0) }
                }
            }
            Tab(value: AppTab.search, role: .search) {
                NavigationStack { SearchScreen() }
            }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        .tabViewSearchActivation(.searchTabSelection)
        .tabViewBottomAccessory {
            if router.selection != nil {
                SelectionBar()
            } else {
                Button { router.add() } label: {
                    Label(tr("Add a task"), systemImage: "plus")
                        .fontWeight(.medium)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 18)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("add-task")
            }
        }
        // The chosen tasks have gone.
        .onChange(of: router.chosenTasks(model).isEmpty) { _, none in if none, router.selection?.isEmpty == false { withAnimation { router.selection = nil } } }
        .modifier(TaskQuestions(active: router.task == nil && router.choice == nil))
        .overlay(alignment: .bottom) { UndoBar() }
        .sheet(item: $router.task) { TaskScreen(id: $0.id) }
        .sheet(item: $router.draft) { NewTaskSheet(draft: $0) }
        .sheet(item: $router.choice) { SelectionSheet(choice: $0) }
        .sheet(item: $router.invitation) { JoinSheet(invitation: $0) { (router.tab, router.lists) = (.lists, [.list($0)]) } }
        .sensoryFeedback(.success, trigger: model.db.done(in: .completed).count) { $1 > $0 }
    }
}
