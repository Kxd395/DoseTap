//
//  UndoSnackbarView.swift
//  DoseTap
//
//  Undo snackbar that appears after dose actions
//  Shows countdown and allows undo within the configured window
//

import SwiftUI
import DoseCore

// MARK: - Undo Snackbar View
@available(iOS 15.0, *)
struct UndoSnackbarView: View {
    let action: UndoableAction
    let remainingTime: TimeInterval
    let totalTime: TimeInterval
    let onUndo: () -> Void
    let onDismiss: () -> Void
    
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor
    
    var body: some View {
        HStack(spacing: 12) {
            // Action icon and text
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Image(systemName: actionIcon)
                        .font(.title3)
                        .foregroundColor(actionColor)
                    
                    Text(actionDescription)
                        .font(.headline)
                        .foregroundColor(.primary)
                }
                
                // Countdown bar
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        // Background
                        RoundedRectangle(cornerRadius: 2)
                            .fill(Color.gray.opacity(0.3))
                            .frame(height: 4)
                        
                        // Progress
                        RoundedRectangle(cornerRadius: 2)
                            .fill(countdownColor)
                            .frame(width: geo.size.width * progress, height: 4)
                            .animation(.linear(duration: 0.1), value: remainingTime)
                    }
                }
                .frame(height: 4)
                
                Text("\(Int(remainingTime))s to undo")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            
            Spacer()
            
            // Undo button
            Button(action: onUndo) {
                Text("Undo")
                    .font(.headline)
                    .foregroundColor(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(Color.orange)
                    .cornerRadius(8)
            }
            .accessibilityLabel("Undo \(actionDescription)")
            .accessibilityHint("Double tap to undo this action")
            
            // Dismiss button
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .padding(8)
            }
            .accessibilityLabel("Dismiss")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(backgroundColor)
        .cornerRadius(12)
        .shadow(color: .black.opacity(reduceTransparency ? 0 : 0.15), radius: 8, x: 0, y: 4)
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(differentiateWithoutColor ? Color.primary.opacity(0.5) : Color.clear, lineWidth: 1)
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Undo available for \(actionDescription). \(Int(remainingTime)) seconds remaining.")
    }
    
    // MARK: - Computed Properties
    
    private var progress: CGFloat {
        guard totalTime > 0 else { return 0 }
        return CGFloat(remainingTime / totalTime)
    }
    
    private var countdownColor: Color {
        if remainingTime < 2 {
            return .red
        } else if remainingTime < totalTime / 2 {
            return .orange
        } else {
            return .green
        }
    }
    
    private var actionIcon: String {
        switch action {
        case .takeDose1: return "1.circle.fill"
        case .takeDose2: return "2.circle.fill"
        case .skipDose: return "forward.fill"
        case .snooze: return "clock.badge.plus"
        case .deleteEvent: return "trash.fill"
        }
    }
    
    private var actionColor: Color {
        switch action {
        case .takeDose1: return .blue
        case .takeDose2: return .green
        case .skipDose: return .orange
        case .snooze: return .purple
        case .deleteEvent: return .red
        }
    }
    
    private var actionDescription: String {
        switch action {
        case .takeDose1: return "Took Dose 1"
        case .takeDose2: return "Took Dose 2"
        case .skipDose(let seq, _): return "Skipped Dose \(seq)"
        case .snooze(let mins): return "Snoozed \(mins) min"
        case .deleteEvent(let snapshot): return "Deleted \(snapshot.displayName)"
        }
    }
    
    private var backgroundColor: Color {
        colorScheme == .dark 
            ? Color(.systemGray6)
            : Color.white
    }
}

// MARK: - Undo Overlay View
@available(iOS 15.0, *)
struct UndoOverlayView: View {
    @ObservedObject var stateManager: UndoStateManager
    
    var body: some View {
        VStack {
            Spacer()

            if let failureMessage = stateManager.failureBannerMessage {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundColor(.orange)
                        .font(.headline)
                    Text(failureMessage)
                        .font(.caption.weight(.medium))
                        .foregroundColor(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Button {
                        stateManager.clearFailureBanner()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .padding(6)
                    }
                    .accessibilityLabel("Dismiss undo alert")
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(Color(.secondarySystemBackground))
                .cornerRadius(12)
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(Color.orange.opacity(0.45), lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.15), radius: 8, x: 0, y: 4)
                .padding(.horizontal, 16)
                .padding(.bottom, stateManager.isVisible ? 8 : 100)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            if stateManager.isVisible, let action = stateManager.currentAction {
                let registration = stateManager.registrationID
                UndoSnackbarView(
                    action: action,
                    remainingTime: stateManager.remainingTime,
                    totalTime: stateManager.activeTotalTime,
                    onUndo: {
                        stateManager.performUndo(expected: registration)
                    },
                    onDismiss: {
                        if stateManager.registrationID == registration { stateManager.dismiss() }
                    }
                )
                .padding(.horizontal, 16)
                .padding(.bottom, 100) // Above tab bar
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: stateManager.isVisible)
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: stateManager.failureBannerMessage)
    }
}

// MARK: - Preview
#if DEBUG
@available(iOS 15.0, *)
struct UndoSnackbarView_Previews: PreviewProvider {
    static var previews: some View {
        VStack {
            Spacer()
            
            UndoSnackbarView(
                action: .takeDose1(at: Date()),
                remainingTime: 3.5,
                totalTime: 5.0,
                onUndo: {},
                onDismiss: {}
            )
            .padding()
            
            UndoSnackbarView(
                action: .takeDose2(at: Date()),
                remainingTime: 1.2,
                totalTime: 5.0,
                onUndo: {},
                onDismiss: {}
            )
            .padding()
            
            Spacer()
        }
        .background(Color(.systemGroupedBackground))
    }
}
#endif
