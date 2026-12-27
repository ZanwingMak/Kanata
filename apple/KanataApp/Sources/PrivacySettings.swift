import SwiftUI

/// 设置中的隐私入口，锁定时不展示任何媒体信息或数量。
struct PrivacySettings: View {
    @Environment(PrivacyController.self) private var privacy
    @Environment(MediaSpace.self) private var space
    @Environment(\.scenePhase) private var phase
    @State private var numeric = true
    @State private var password = ""
    @State private var confirmation = ""
    @State private var oldPassword = ""
    @State private var editing = false
    @State private var message: String?
    @State private var operation: Task<Void, Never>?
    @State private var clearing = false
    private enum Field { case original, password, confirmation }
    @FocusState private var focusedField: Field?

    private var creating: Bool { !privacy.configured || editing }
    private var canSubmit: Bool {
        !privacy.busy && !password.isEmpty && (!creating || !confirmation.isEmpty) && (!editing || !oldPassword.isEmpty)
    }

    var body: some View {
        Group {
            if privacy.accessUnavailable {
                Section("访问保护") {
                    hint(PrivacyError.storage.localizedDescription)
                    Button("重新读取", action: privacy.loadRecord)
                }
            } else if space.isPrivate && !editing {
                preferences
            } else {
                passwordForm
            }
        }
        .disabled(privacy.busy)
        .onChange(of: phase) { _, phase in
            if phase == .background {
                operation?.cancel()
                clearFields()
            }
        }
        .onDisappear {
            operation?.cancel()
            clearFields()
        }
        .alert("隐私空间", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(message ?? "")
        }
    }

    /// 密码和确认输入采用相同键盘；已设密码时只展示解锁操作。
    private var passwordForm: some View {
        Section {
            if editing {
                passwordField("原密码", text: $oldPassword, numeric: privacy.numeric, field: .original)
            }
            if creating {
                Picker("密码类型", selection: $numeric) {
                    Text("简单密码").tag(true)
                    Text("复杂密码").tag(false)
                }
                .pickerStyle(.segmented)
                .onChange(of: numeric) { _, _ in
                    password = ""
                    confirmation = ""
                }
                hint(numeric ? "请输入 6 位数字。" : "至少 8 个字符，需包含字母和数字。")
            }
            passwordField(creating ? "新密码" : "空间密码", text: $password,
                          numeric: creating ? numeric : privacy.numeric, field: .password)
                #if os(iOS)
                .toolbar {
                    ToolbarItemGroup(placement: .keyboard) {
                        Spacer()
                        Button("收起键盘") { focusedField = nil }
                    }
                }
                #endif
            if creating {
                passwordField("再次输入新密码", text: $confirmation, numeric: numeric, field: .confirmation)
            }
            if privacy.busy {
                ProgressView("正在验证…")
            }
            Button(action: submit) {
                Label(editing ? "保存新密码" : creating ? "创建并进入" : "解锁进入", systemImage: "lock.open")
            }
            .buttonStyle(KanataPrimaryButtonStyle())
            .disabled(!canSubmit)
            if editing {
                Button("取消修改") {
                    clearFields()
                    editing = false
                }
            }
            #if os(iOS)
            if !creating && privacy.biometricsEnabled {
                Button {
                    run { try await privacy.authenticateBiometrics() }
                } label: {
                    Label("使用\(privacy.biometricName ?? "生物识别")解锁",
                          systemImage: privacy.biometricName == "触控 ID" ? "touchid" : "faceid")
                }
            }
            #endif
        } header: {
            Text(editing ? "修改空间密码" : creating ? "创建隐私空间" : "解锁隐私空间")
        } footer: {
            hint(creating
                 ? "媒体源、收藏和进度仅保存在本机，不参与 iCloud 同步。请记住密码，忘记后无法重置。"
                 : "进入后台会自动锁定。原始视频文件仍可在原来的位置访问。")
        }
    }

    /// 解锁后才能管理私密播放偏好和身份验证方式。
    @ViewBuilder
    private var preferences: some View {
        @Bindable var space = space
        Section {
            Button("锁定并返回普通媒体库", systemImage: "lock.fill") { privacy.lock() }
            Button("修改空间密码", systemImage: "key") {
                numeric = privacy.numeric
                editing = true
            }
            Toggle(isOn: $space.lockOnInactive) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("暂时离开也锁定")
                    hint("打开应用切换器或控制中心时立即锁定。关闭后，进入后台仍会锁定。")
                }
            }
            #if os(iOS)
            if privacy.biometricName != nil || privacy.biometricsEnabled {
                Toggle("使用\(privacy.biometricName ?? "生物识别")解锁", isOn: Binding(
                    get: { privacy.biometricsEnabled },
                    set: { enabled in
                        run {
                            if enabled {
                                try await privacy.authenticateBiometrics()
                            } else {
                                try privacy.disableBiometrics()
                            }
                        }
                    }
                ))
            }
            #endif
        } header: {
            Text("访问保护")
        } footer: {
            hint("锁定时停止播放。媒体源和观看记录不参与 iCloud 同步，原始文件仍可从原位置访问。")
        }

        Section("私密播放") {
            Toggle(isOn: $space.autoMatch) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("自动搜索弹幕")
                    hint(space.settings.isFullFeatureAccessEnabled
                         ? "开启后可能向弹幕服务发送片名和文件指纹。关闭后仍可手动搜索。"
                         : "可在“弹幕与账户”启用来源。自动搜索可能发送片名和文件指纹。")
                }
            }
            Toggle("自动查找同目录字幕", isOn: $space.autoSubtitles)
            Toggle("默认连续播放", isOn: $space.continuous)
            Toggle(isOn: $space.saveHistory) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("保存观看记录")
                    hint("关闭后不再记录新进度，已有记录可单独清除。")
                }
            }
            Button("清除隐私空间观看记录", role: .destructive) { clearing = true }
                .alert("清除所有私密观看记录？", isPresented: $clearing) {
                    Button("取消", role: .cancel) {}
                    Button("清除记录", role: .destructive) {
                        space.progress.clear()
                        space.historyRevision += 1
                    }
                } message: {
                    Text("保留视频、媒体源和收藏。普通空间不受影响。")
                }
        }
    }

    /// 使用系统安全输入框，简单密码仅提示数字键盘，提交时再次校验。
    private func passwordField(_ title: String, text: Binding<String>, numeric: Bool, field: Field) -> some View {
        SecureField(title, text: text)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            #if os(iOS)
            .keyboardType(numeric ? .numberPad : .default)
            .focused($focusedField, equals: field)
            .submitLabel(creating && field != .confirmation ? .next : .done)
            .onSubmit {
                if field == .original { focusedField = .password }
                else if field == .password && creating { focusedField = .confirmation }
                else if canSubmit { submit() }
            }
            #endif
    }

    /// 让长说明随系统字号换行，并限制平板上的阅读宽度。
    private func hint(_ text: String) -> some View {
        Text(text)
            .font(.footnote)
            .lineSpacing(4)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            #if os(iOS)
            .frame(maxWidth: 580, alignment: .leading)
            #endif
    }

    /// 新密码需符合所选类型并两次一致，验证已有密码时不改变其内容。
    private func submit() {
        focusedField = nil
        if creating {
            let valid = numeric
                ? password.utf8.count == 6 && password.utf8.allSatisfy { (48...57).contains($0) }
                : password.count >= 8 && password.contains(where: \.isLetter) && password.contains(where: \.isNumber)
            guard valid else {
                message = numeric ? "简单密码需要 6 位数字。" : "复杂密码至少 8 个字符，需包含字母和数字。"
                return
            }
            guard password == confirmation else {
                message = "两次输入的密码不一致。"
                return
            }
        }
        run {
            try await privacy.submit(password: password, numeric: numeric, oldPassword: oldPassword)
            if editing {
                editing = false
                message = "空间密码已更新。"
            }
        }
    }

    /// 离开界面时取消认证，避免返回普通媒体库后延迟解锁。
    private func run(_ action: @escaping @MainActor () async throws -> Void) {
        operation?.cancel()
        operation = Task {
            defer { clearFields() }
            do {
                try await action()
            } catch is CancellationError {
                return
            } catch {
                message = error.localizedDescription
            }
        }
    }

    /// 操作结束后清空所有密码字段。
    private func clearFields() {
        oldPassword = ""
        password = ""
        confirmation = ""
    }
}
