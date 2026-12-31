//  Standalone audio preview sheet with artwork, scrubber, controls,
//  export to document picker, and PiP activation. Extracted from
//  AIChatView.swift.

import AVFoundation
import SwiftUI
import UIKit

// MARK: - psyche:// Audio Preview (standalone sheet)

struct PsycheAudioPreviewView: View {
    let fileURL: URL
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var player = GlobalAudioPlayer.shared
    @State private var showShareSheet = false
    @State private var showSavePicker = false
    @State private var artworkImage: UIImage? = nil

    var body: some View {
        ZStack(alignment: .top) {
            backgroundLayer

            VStack(spacing: 0) {
                topBar
                Spacer()
                artworkSection
                    .padding(.horizontal, PsycheSpacing.xxxl)
                    .padding(.bottom, PsycheSpacing.xxl)
                trackInfoRow
                progressSection
                    .padding(.horizontal, PsycheSpacing.xxxl)
                    .padding(.bottom, PsycheSpacing.xxl)
                controlRow
                    .padding(.bottom, PsycheSpacing.lg)
                Spacer()
                bottomBar
            }
        }
        .onAppear {
            // If not already playing this file, start playback
            if !player.isActive(url: fileURL) {
                player.play(url: fileURL)
            }
            loadArtwork()
        }
        .onDisappear {
            // Playback continues; the floating PiP capsule is shown
            // automatically whenever audio is loaded. The capsule's close
            // button is the user-facing way to stop playback.
        }
        .sheet(isPresented: $showShareSheet) {
            PsycheShareSheet(url: fileURL)
        }
        .sheet(isPresented: $showSavePicker) {
            AudioFileSavePicker(url: fileURL)
        }
    }

    // MARK: - Background

    private var backgroundLayer: some View {
        PsycheColors.bgCanvas
            .overlay {
                if let artworkImage {
                    // Limit the artwork to a soft wash. Text and controls retain
                    // the canvas contrast even on white album covers.
                    Image(uiImage: artworkImage)
                        .resizable()
                        .scaledToFill()
                        .blur(radius: PsycheSpacing.xxxl, opaque: true)
                        .opacity(0.16)
                }
            }
            .clipped()
            .ignoresSafeArea()
            .accessibilityHidden(true)
    }

    // MARK: - Top Bar

    private var topBar: some View {
        HStack {
            Button {
                dismiss()
            } label: {
                PsycheIconView(.close, size: PsycheIconMetrics.inline)
                    .foregroundStyle(PsycheColors.textPrimary)
                    .frame(width: PsycheControlHeight.standard, height: PsycheControlHeight.standard)
                    .contentShape(Circle())
                    .modifier(PsycheFloatingGlassSurface(shape: Circle()))
            }
            .buttonStyle(.plain)

            Spacer()

            Button {
                showSavePicker = true
            } label: {
                PsycheIconView(.download, size: PsycheIconMetrics.inline)
                    .offset(y: -1)
                    .foregroundStyle(PsycheColors.textPrimary)
                    .frame(width: PsycheControlHeight.standard, height: PsycheControlHeight.standard)
                    .contentShape(Circle())
                    .modifier(PsycheFloatingGlassSurface(shape: Circle()))
            }
            .buttonStyle(.plain)

            Button {
                showShareSheet = true
            } label: {
                PsycheIconView(systemName: "square.and.arrow.up", size: PsycheIconMetrics.inline)
                    .offset(y: -1)
                    .foregroundStyle(PsycheColors.textPrimary)
                    .frame(width: PsycheControlHeight.standard, height: PsycheControlHeight.standard)
                    .contentShape(Circle())
                    .modifier(PsycheFloatingGlassSurface(shape: Circle()))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, PsycheSpacing.md)
        .padding(.top, 13)
        .padding(.bottom, PsycheSpacing.xs)
    }

    // MARK: - Artwork

    @ViewBuilder
    private var artworkSection: some View {
        if let img = artworkImage {
            Image(uiImage: img)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: PsycheRadius.card, style: .continuous))
                .shadow(color: PsycheColors.borderHeavy, radius: PsycheSpacing.xl, y: PsycheSpacing.smPlus)
                .frame(maxWidth: .infinity)
                .aspectRatio(1, contentMode: .fit)
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: PsycheRadius.card, style: .continuous)
                    .fill(PsycheColors.bgRecess)
                PsycheIconView(systemName: "waveform", size: PsycheSpacing.s64)
                    .foregroundStyle(PsycheColors.messageHighlight)
            }
            .frame(maxWidth: .infinity)
            .aspectRatio(1, contentMode: .fit)
        }
    }

    // MARK: - Track Info

    private var trackInfoRow: some View {
        HStack {
            VStack(alignment: .leading, spacing: PsycheSpacing.xs) {
                Text(displayTitle)
                    .font(PsycheTypography.headlineSmall)
                    .lineLimit(1)
                    .foregroundStyle(PsycheColors.textPrimary)
                Text(displaySubtitle)
                    .font(PsycheTypography.bodyMedium)
                    .lineLimit(1)
                    .foregroundStyle(PsycheColors.textSecondary)
            }
            Spacer()
        }
        .padding(.horizontal, PsycheSpacing.xxxl)
        .padding(.bottom, PsycheSpacing.xl)
    }

    // MARK: - Progress

    private var progressSection: some View {
        VStack(spacing: PsycheSpacing.sm) {
            // Custom progress bar
            GeometryReader { geo in
                let progress = player.duration > 0 ? player.currentTime / player.duration : 0
                ZStack(alignment: .leading) {
                    // Background track
                    Capsule()
                        .fill(PsycheColors.bgProgressTrack)
                        .frame(height: 5)
                    // Played portion
                    Capsule()
                        .fill(PsycheColors.messageHighlight)
                        .frame(width: max(0, geo.size.width * CGFloat(progress)), height: 5)
                    // Drag handle
                    Circle()
                        .fill(PsycheColors.messageHighlight)
                        .frame(width: 14, height: 14)
                        .offset(x: max(0, geo.size.width * CGFloat(progress) - 7))
                }
                .frame(height: 14)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            let ratio = max(0, min(1, value.location.x / geo.size.width))
                            player.debouncedSeek(to: TimeInterval(ratio) * player.duration)
                        }
                )
            }
            .frame(height: 14)

            // Time labels
            HStack {
                Text(formatTime(player.currentTime))
                Spacer()
                Text(formatTime(player.duration))
            }
            .font(PsycheTypography.micro.monospacedDigit())
            .foregroundStyle(PsycheColors.textSecondary)
        }
    }

    // MARK: - Controls

    private var controlRow: some View {
        HStack(spacing: PsycheSpacing.xxl) {
            Button { player.skip(by: -10) } label: {
                PsycheIconView(systemName: "gobackward.10", size: PsycheIconMetrics.listIconColumn)
                    .frame(width: PsycheControlHeight.standard, height: PsycheControlHeight.standard)
                    .foregroundStyle(PsycheColors.textPrimary)
            }
            .buttonStyle(.plain)

            Button { player.togglePlayPause() } label: {
                PsycheIconView(player.isPlaying ? .pause : .play, size: PsycheIconMetrics.emptyState)
                    .frame(width: PsycheSpacing.s64, height: PsycheSpacing.s64)
                    .floatingGlassControl(in: Circle(), style: .selected)
            }
            .buttonStyle(.plain)

            Button { player.skip(by: 10) } label: {
                PsycheIconView(systemName: "goforward.10", size: PsycheIconMetrics.listIconColumn)
                    .frame(width: PsycheControlHeight.standard, height: PsycheControlHeight.standard)
                    .foregroundStyle(PsycheColors.textPrimary)
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, PsycheSpacing.sm)
    }

    // MARK: - Bottom Bar

    private var bottomBar: some View {
        HStack {
            // Playback speed menu
            Menu {
                ForEach([0.5, 0.75, 1.0, 1.25, 1.5, 2.0] as [Float], id: \.self) { r in
                    Button {
                        player.setRate(r)
                    } label: {
                        if player.rate == r { PsycheLabel(rateDisplayLabel(r), icon: .check) }
                        else { Text(rateDisplayLabel(r)) }
                    }
                }
            } label: {
                ZStack(alignment: .topTrailing) {
                    Circle()
                        .fill(.clear)
                        .frame(width: PsycheControlHeight.standard, height: PsycheControlHeight.standard)
                        .modifier(PsycheFloatingGlassSurface(shape: Circle()))
                    PsycheIconView(.speedometer, size: PsycheIconMetrics.action)
                        .foregroundStyle(PsycheColors.textPrimary)
                        .frame(width: PsycheControlHeight.standard, height: PsycheControlHeight.standard)
                }
                .overlay(alignment: .topTrailing) {
                    Text(rateLabel(player.rate))
                        .font(PsycheTypography.micro.bold().monospacedDigit())
                        .foregroundStyle(PsycheColors.glassButtonLabel)
                        .padding(.horizontal, PsycheSpacing.glassRim)
                        .padding(.vertical, PsycheSpacing.px)
                        .background(PsycheColors.glassButtonGold, in: Capsule())
                        .offset(x: 4, y: -2)
                }
                .frame(width: PsycheSpacing.s56, height: PsycheSpacing.s56)
                .contentShape(Circle())
            }

            Spacer()

            Button {
                dismiss()
            } label: {
                ZStack {
                    Circle()
                        .fill(.clear)
                        .frame(width: PsycheControlHeight.standard, height: PsycheControlHeight.standard)
                        .modifier(PsycheFloatingGlassSurface(shape: Circle()))
                    PsycheIconView(.pictureInPicture, size: PsycheIconMetrics.inline)
                        .foregroundStyle(PsycheColors.textPrimary)
                }
            }
            .buttonStyle(.plain)
        }
        .padding(.leading, max(0, PsycheDisplayGeometry.concentricEdgeInset(forCapsuleHeight: 44) - 6))
        .padding(.trailing, PsycheDisplayGeometry.concentricEdgeInset(forCapsuleHeight: 44))
        .padding(.bottom, max(0, PsycheDisplayGeometry.concentricEdgeInset(forCapsuleHeight: 44)
                              - PsycheDisplayGeometry.bottomSafeAreaInset))
    }

    // MARK: - Helpers

    private var displayTitle: String {
        fileURL.deletingPathExtension().lastPathComponent
    }

    private var displaySubtitle: String {
        fileURL.pathExtension.uppercased() + " Audio"
    }

    private func loadArtwork() {
        let url = fileURL
        Task.detached(priority: .userInitiated) {
            let asset = AVAsset(url: url)
            let formats: [AVMetadataFormat] = [.iTunesMetadata, .id3Metadata, .isoUserData]
            var foundImage: UIImage? = nil
            for format in formats {
                guard foundImage == nil else { break }
                if let items = try? await asset.loadMetadata(for: format) {
                    for item in items {
                        if item.commonKey == .commonKeyArtwork {
                            if let data = try? await item.load(.dataValue),
                               let img = UIImage(data: data) {
                                foundImage = img
                                break
                            }
                        }
                    }
                }
            }
            if foundImage == nil {
                if let items = try? await asset.load(.commonMetadata) {
                    for item in items {
                        if item.commonKey == .commonKeyArtwork {
                            if let data = try? await item.load(.dataValue),
                               let img = UIImage(data: data) {
                                foundImage = img
                                break
                            }
                        }
                    }
                }
            }
            let artwork = foundImage
            await MainActor.run {
                if let img = artwork {
                    artworkImage = img
                }
            }
        }
    }

    private func formatTime(_ t: TimeInterval) -> String {
        let m = Int(t) / 60
        let s = Int(t) % 60
        return String(format: "%d:%02d", m, s)
    }

    private func rateLabel(_ r: Float) -> String {
        if r == Float(Int(r)) { return "\(Int(r))x" }
        return String(format: "%.2gx", r)
    }

    private func rateDisplayLabel(_ r: Float) -> String {
        if r == Float(Int(r)) { return "Speed \(Int(r))x" }
        return String(format: "Speed %.2gx", r)
    }
}

// MARK: - Audio File Save Picker

private struct AudioFileSavePicker: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forExporting: [url], asCopy: true)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator() }

    class Coordinator: NSObject, UIDocumentPickerDelegate {}
}
