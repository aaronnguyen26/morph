import SwiftUI
import AppKit

/// Sleek Liquid Glass Account Manager dropdown for Google Calendar accounts.
/// Modeled after YTMProfileSwitcherView, allowing users to connect multiple Gmail
/// accounts and toggle each calendar's visibility in the unified view.
public struct CalendarAccountSwitcherView: View {
    @ObservedObject var calendar: CalendarModel
    public let onDismiss: () -> Void
    
    @State private var hoveredAccountId: String? = nil
    @State private var hoveredAction: String? = nil
    @State private var confirmRemoveEmail: String? = nil
    
    public init(calendar: CalendarModel, onDismiss: @escaping () -> Void) {
        self.calendar = calendar
        self.onDismiss = onDismiss
    }
    
    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            headerView
            
            Divider()
                .background(Color.white.opacity(0.12))
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
            
            ScrollView(.vertical, showsIndicators: true) {
                accountsSection
            }
            .frame(maxHeight: 112)
            
            Divider()
                .background(Color.white.opacity(0.12))
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
            
            actionsSection
        }
        .frame(width: 310)
        .fixedSize(horizontal: true, vertical: false)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color(hex: "#121318").opacity(0.88))
                .background(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(.ultraThinMaterial)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .stroke(
                            LinearGradient(
                                colors: [Color.white.opacity(0.35), Color(hex: "#4285f4").opacity(0.24), Color.white.opacity(0.10)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 1
                        )
                )
                .shadow(color: Color.black.opacity(0.50), radius: 24, x: 0, y: 12)
        )
        .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .onTapGesture { }
    }
    
    // MARK: - Header
    private var headerView: some View {
        HStack(spacing: 8) {
            Image(systemName: "calendar")
                .font(.system(size: 12, weight: .bold))
                .foregroundColor(Color(hex: "#4285f4"))
                .frame(width: 22, height: 22)
                .background(Circle().fill(Color.white.opacity(0.10)))
            
            Text("Manage Accounts")
                .font(.system(size: 13, weight: .bold, design: .rounded))
                .foregroundColor(.white)
            
            Spacer()
            
            Button(action: {
                MorphHaptics.levelChange()
                onDismiss()
            }) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(Color.white.opacity(0.65))
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(Color.white.opacity(0.08)))
            }
            .buttonStyle(.plain)
            .help("Close")
        }
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .padding(.bottom, 4)
    }
    
    // MARK: - Accounts Section
    private var accountsSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(calendar.accounts.isEmpty ? "GOOGLE ACCOUNT" : "USE IN GOOGLE CALENDAR")
                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                    .foregroundColor(Color.white.opacity(0.48))
                    .tracking(0.6)
                
                Spacer()
                
                if !calendar.accounts.isEmpty {
                    Text("\(calendar.accounts.filter(\.isVisible).count)/\(calendar.accounts.count)")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundColor(Color.white.opacity(0.60))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(Capsule().fill(Color.white.opacity(0.10)))
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 2)
            
            if calendar.accounts.isEmpty {
                VStack(spacing: 8) {
                    Text("No Google Calendar Connected")
                        .font(.system(size: 12, weight: .medium, design: .rounded))
                        .foregroundColor(Color.white.opacity(0.70))
                    
                    Button(action: {
                        MorphHaptics.levelChange()
                        onDismiss()
                        calendar.openInlineSignIn()
                    }) {
                        HStack(spacing: 6) {
                            MorphGoogleGLogo()
                                .frame(width: 12, height: 12)
                            Text("Sign In with Google")
                                .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                                .foregroundColor(.white)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 6)
                        .background(
                            Capsule()
                                .fill(Color.white.opacity(0.14))
                                .overlay(Capsule().stroke(Color.white.opacity(0.28), lineWidth: 0.8))
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(calendar.isAddingAccountOAuth)
                    .opacity(calendar.isAddingAccountOAuth ? 0.5 : 1.0)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
            } else {
                VStack(spacing: 3) {
                    ForEach(calendar.accounts) { account in
                        accountRow(account)
                    }
                }
                .padding(.horizontal, 10)
            }
        }
    }
    
    private func accountRow(_ account: CalendarAccount) -> some View {
        let isHovered = (hoveredAccountId == account.id)
        let acctColor = Color(hex: account.colorHex)
        
        return HStack(spacing: 10) {
            // Account Visibility Toggle Button (Avatar + Colored Ring)
            Button(action: {
                MorphHaptics.alignment()
                withAnimation(.spring(response: 0.22, dampingFraction: 0.84)) {
                    calendar.toggleAccountVisibility(email: account.email)
                }
            }) {
                HStack(spacing: 10) {
                    MorphAvatarView(
                        image: nil,
                        imageURL: account.avatarURL,
                        initials: account.displayName,
                        size: 28
                    )
                    .clipShape(Circle())
                    .overlay(
                        Circle()
                            .stroke(account.isVisible ? acctColor : Color.white.opacity(0.20), lineWidth: 1.4)
                    )
                    .opacity(account.isVisible ? 1.0 : 0.48)
                    
                    VStack(alignment: .leading, spacing: 1.5) {
                        Text(account.displayName)
                            .font(.system(size: 12, weight: account.isVisible ? .semibold : .regular, design: .rounded))
                            .foregroundColor(account.isVisible ? .white : Color.white.opacity(0.48))
                            .lineLimit(1)
                        
                        Text(account.email)
                            .font(.system(size: 10, weight: .regular))
                            .foregroundColor(Color.white.opacity(account.isVisible ? 0.68 : 0.48))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    
                    Spacer(minLength: 4)
                    
                    // Interactive ON/OFF Switch Button (replaces eye icon)
                    ZStack(alignment: account.isVisible ? .trailing : .leading) {
                        Capsule()
                            .fill(account.isVisible ? acctColor : Color.white.opacity(0.14))
                            .frame(width: 30, height: 17)
                            .overlay(
                                Capsule()
                                    .stroke(account.isVisible ? acctColor.opacity(0.85) : Color.white.opacity(0.18), lineWidth: 0.7)
                            )
                        
                        Circle()
                            .fill(Color.white)
                            .shadow(color: Color.black.opacity(0.28), radius: 1.5, y: 0.5)
                            .frame(width: 13, height: 13)
                            .padding(.horizontal, 2)
                    }
                    .animation(.spring(response: 0.22, dampingFraction: 0.8), value: account.isVisible)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(account.isVisible ? "Use in Google Calendar: ON — Click to turn off \(account.email)" : "Use in Google Calendar: OFF — Click to turn on \(account.email)")
            
            if confirmRemoveEmail == account.email {
                Button(action: {
                    MorphHaptics.levelChange()
                    confirmRemoveEmail = nil
                    calendar.removeAccount(email: account.email)
                }) {
                    Text("Remove?")
                        .font(.system(size: 9, weight: .bold, design: .rounded))
                        .foregroundColor(.white)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color(hex: "#ff4d6d").opacity(0.85)))
                }
                .buttonStyle(.plain)
                .help("Click again to confirm disconnecting \(account.email)")
            } else if isHovered || calendar.accounts.count > 1 {
                Button(action: {
                    MorphHaptics.alignment()
                    withAnimation(.easeInOut(duration: 0.15)) {
                        confirmRemoveEmail = account.email
                    }
                }) {
                    Image(systemName: "trash")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(Color(hex: "#ff4d6d").opacity(isHovered ? 0.95 : 0.50))
                        .frame(width: 22, height: 22)
                        .background(Circle().fill(Color.white.opacity(isHovered ? 0.08 : 0.0)))
                }
                .buttonStyle(.plain)
                .help("Disconnect \(account.email)")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(
                    account.isVisible
                        ? Color.white.opacity(isHovered ? 0.12 : 0.08)
                        : (isHovered ? Color.white.opacity(0.06) : Color.clear)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(account.isVisible ? acctColor.opacity(0.28) : Color.clear, lineWidth: 0.8)
                )
        )
        .onHover { inside in
            hoveredAccountId = inside ? account.id : nil
            if !inside && confirmRemoveEmail == account.email {
                confirmRemoveEmail = nil
            }
        }
    }
    
    // MARK: - Actions
    private var actionsSection: some View {
        VStack(spacing: 4) {
            if calendar.isAddingAccountOAuth {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                        .tint(.white)
                    
                    Text("Waiting for browser sign-in...")
                        .font(.system(size: 11.5, weight: .medium, design: .rounded))
                        .foregroundColor(Color.white.opacity(0.85))
                        .lineLimit(1)
                    
                    Spacer()
                    
                    Button(action: {
                        MorphHaptics.levelChange()
                        calendar.cancelInlineSignIn()
                    }) {
                        Text("Cancel")
                            .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                            .foregroundColor(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(
                                Capsule()
                                    .fill(Color(hex: "#ff4d6d").opacity(0.75))
                            )
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color(hex: "#4285f4").opacity(0.14))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .stroke(Color(hex: "#4285f4").opacity(0.32), lineWidth: 0.8)
                        )
                )
            }
            
            Button(action: {
                MorphHaptics.levelChange()
                onDismiss()
                calendar.openInlineSignIn()
            }) {
                HStack(spacing: 8) {
                    MorphGoogleGLogo()
                        .frame(width: 13, height: 13)
                    
                    Text("Add Google Account...")
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .foregroundColor(.white)
                    
                    Spacer()
                    
                    Image(systemName: "plus.circle.fill")
                        .font(.system(size: 12))
                        .foregroundColor(Color(hex: "#4285f4"))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(hoveredAction == "add" && !calendar.isAddingAccountOAuth ? Color.white.opacity(0.16) : Color.white.opacity(0.08))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .stroke(Color.white.opacity(0.20), lineWidth: 0.8)
                        )
                )
                .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(calendar.isAddingAccountOAuth)
            .opacity(calendar.isAddingAccountOAuth ? 0.5 : 1.0)
            .onHover { hoveredAction = $0 ? "add" : nil }
            
            Button(action: {
                MorphHaptics.levelChange()
                calendar.syncWithGoogle()
                onDismiss()
            }) {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(Color.white.opacity(0.80))
                    
                    Text("Sync All Calendars")
                        .font(.system(size: 11.5, weight: .medium, design: .rounded))
                        .foregroundColor(Color.white.opacity(0.85))
                    
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(hoveredAction == "sync" ? Color.white.opacity(0.08) : Color.clear)
                )
                .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(.plain)
            .onHover { hoveredAction = $0 ? "sync" : nil }
        }
        .padding(.horizontal, 8)
        .padding(.bottom, 8)
    }
}
