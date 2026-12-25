import RunLeoCore
import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router

    var body: some View {
        if !model.db.hasAccount {
            // The next user starts with My Day.
            SignInScreen().onAppear { (router.tab, router.lists, router.task) = (.myDay, [], nil) }
        } else if model.db.defaultList == nil {
            FirstSync()
        } else {
            MainTabs()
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
            Tab(tr("Plans"), systemImage: "calendar", value: AppTab.plans) {
                NavigationStack { PlansScreen() }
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
        .overlay(alignment: .bottom) { UndoBar() }
        .sheet(item: $router.task) { TaskScreen(id: $0.id) }
        .sheet(item: $router.draft) { NewTaskSheet(draft: $0) }
        .sensoryFeedback(.success, trigger: model.db.done(in: .completed).count) { $1 > $0 }
    }
}

/// Shown for a few seconds after a task is deleted.
private struct UndoBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let task = model.deleted {
            HStack {
                Text(tr("Task deleted"))
                Spacer()
                Button(tr("Undo")) {
                    withAnimation {
                        model.edit { $0.restore(task) }
                        model.deleted = nil
                    }
                }
                .fontWeight(.semibold)
            }
            .padding(.horizontal, 20)
            .frame(height: 50)
            .glassEffect()
            .padding(.horizontal, 21)
            .padding(.bottom, 132)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .task(id: task.id) {
                try? await Task.sleep(for: .seconds(5))
                if !Task.isCancelled { withAnimation { model.deleted = nil } }
            }
        }
    }
}

/// The first sync after signing in brings the lists.
private struct FirstSync: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let error = model.syncError {
            ContentUnavailableView {
                Label(error.text, systemImage: "icloud.slash")
            } actions: {
                Button(tr("Try again")) { Task { await model.sync() } }.buttonStyle(.glassProminent)
                Button(tr("Sign out")) { Task { await model.signOut() } }
            }
        } else {
            ProgressView().controlSize(.large).task { await model.sync() }
        }
    }
}

/// Appears when changes cannot be sent.
struct SyncNotice: View {
    @Environment(AppModel.self) private var model
    @State private var signingIn = false

    var body: some View {
        if !model.signedIn || model.syncError != nil {
            Button {
                if model.signedIn { Task { await model.sync() } } else { signingIn = true }
            } label: {
                Label {
                    VStack(alignment: .leading) {
                        Text(model.signedIn ? model.syncError?.text ?? "" : tr("Sign in again to sync"))
                        if model.db.pending > 0 {
                            Text(tr("Waiting to be sent: {0}", model.db.pending)).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                } icon: { Image(systemName: "icloud.slash") }
            }
            .sheet(isPresented: $signingIn) { SignInScreen() }
            .onChange(of: model.signedIn) { if model.signedIn { signingIn = false } }
        }
    }
}
