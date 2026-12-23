import SwiftUI

struct Knob: View {
    let title: String
    @Binding var value: Float
    let range: ClosedRange<Float>
    let step: Float
    let reset: Float
    let format: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title)
                Spacer()
                Text(String(format: format, value))
                    .monospacedDigit().foregroundStyle(.secondary)
                Button { value = reset } label: { Image(systemName: "arrow.counterclockwise") }
                    .font(.caption)
            }
            .font(.subheadline)
            Slider(value: $value, in: range, step: step)
        }
    }
}

struct BandSlider: View {
    @Binding var gain: Float
    private let height: CGFloat = 220
    private let limit: Float = 15

    var body: some View {
        let y = CGFloat((limit - gain) / (2 * limit)) * height
        ZStack(alignment: .top) {
            Capsule().fill(Color.gray.opacity(0.3)).frame(width: 6, height: height)
            Rectangle().fill(Color.purple)
                .frame(width: 6, height: abs(y - height / 2))
                .offset(y: min(y, height / 2))
            Circle().fill(Color.white).frame(width: 22, height: 22).offset(y: y - 11)
        }
        .frame(width: 34, height: height, alignment: .top)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
            let ratio = Float(min(max(drag.location.y / height, 0), 1))
            let new = ((limit - ratio * 2 * limit) * 2).rounded() / 2
            if new != gain { gain = new }
        })
    }
}

struct EQView: View {
    @EnvironmentObject var player: Player
    @State private var naming = false
    @State private var presetName = ""

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    presets
                    bass
                    graphic
                    slowed
                    output
                }
                .padding()
            }
            .navigationTitle("Sound")
            .toolbar {
                Button("Save preset") {
                    presetName = ""
                    naming = true
                }
            }
            .alert("Name your preset", isPresented: $naming) {
                TextField("My bass", text: $presetName)
                Button("Save") { player.savePreset(named: presetName) }
                Button("Cancel", role: .cancel) {}
            }
            .safeAreaInset(edge: .bottom) { MiniPlayer() }
        }
    }

    private var presets: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack {
                ForEach(SoundPreset.builtIn) { preset in
                    Button(preset.name) { player.settings = preset.settings }
                        .buttonStyle(.bordered)
                }
                ForEach(player.userPresets) { preset in
                    Button(preset.name) { player.settings = preset.settings }
                        .buttonStyle(.borderedProminent)
                        .contextMenu {
                            Button("Delete", role: .destructive) { player.deletePreset(preset) }
                        }
                }
            }
        }
    }

    private var bass: some View {
        card("Bass") {
            Knob(title: "Sub boost", value: $player.settings.sub, range: -12...18, step: 0.5,
                 reset: 0, format: "%+.1f dB")
            Knob(title: "Sub reaches up to", value: $player.settings.subFreq, range: 25...90, step: 1,
                 reset: 45, format: "%.0f Hz")
            Knob(title: "808 boost", value: $player.settings.boom, range: -12...18, step: 0.5,
                 reset: 0, format: "%+.1f dB")
            Knob(title: "808 frequency", value: $player.settings.boomFreq, range: 30...100, step: 1,
                 reset: 55, format: "%.0f Hz")
            Knob(title: "808 width", value: $player.settings.boomWidth, range: 0.3...2, step: 0.1,
                 reset: 1, format: "%.1f oct")
            Knob(title: "Punch (kick)", value: $player.settings.punch, range: -12...12, step: 0.5,
                 reset: 0, format: "%+.1f dB")
            Knob(title: "Mud (lower = cleaner)", value: $player.settings.mud, range: -12...6, step: 0.5,
                 reset: 0, format: "%+.1f dB")
        }
    }

    private var graphic: some View {
        card("31-band EQ") {
            ScrollViewReader { proxy in
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Button("Bass") { withAnimation { proxy.scrollTo(0, anchor: .leading) } }
                        Button("Mids") { withAnimation { proxy.scrollTo(17, anchor: .center) } }
                        Button("Highs") { withAnimation { proxy.scrollTo(30, anchor: .trailing) } }
                        Spacer()
                        Button("Reset") { player.settings.bands = [Float](repeating: 0, count: 31) }
                    }
                    .buttonStyle(.bordered)
                    .font(.caption)
                    ScrollView(.horizontal) {
                        HStack(spacing: 8) {
                            ForEach(0..<31, id: \.self) { i in
                                VStack(spacing: 14) {
                                    Text(String(format: "%+.1f", player.settings.bands[i]))
                                        .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                                    BandSlider(gain: $player.settings.bands[i])
                                    Text(label(eqFrequencies[i]))
                                        .font(.caption.bold())
                                        .frame(width: 36, height: 34)
                                        .contentShape(Rectangle())
                                        .onTapGesture(count: 2) { player.settings.bands[i] = 0 }
                                }
                                .id(i)
                            }
                        }
                        .padding(.vertical, 8)
                    }
                }
            }
            Text("Swipe on the Hz numbers to scroll. Double-tap a number to zero it.")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }

    private var slowed: some View {
        card("Slowed + reverb") {
            Knob(title: "Speed (pitch follows)", value: $player.settings.speed, range: 0.5...1.5, step: 0.01,
                 reset: 1, format: "%.2fx")
            Knob(title: "Reverb", value: $player.settings.reverb, range: 0...1, step: 0.01,
                 reset: 0, format: "%.2f")
            Picker("Room", selection: $player.settings.room) {
                Text("Room").tag(0)
                Text("Hall").tag(1)
                Text("Big").tag(2)
                Text("Plate").tag(3)
                Text("Church").tag(4)
            }
            .pickerStyle(.segmented)
            Knob(title: "No reverb or echo below", value: $player.settings.dryBassBelow, range: 20...600, step: 10,
                 reset: 250, format: "%.0f Hz")
            Knob(title: "Echo", value: $player.settings.echo, range: 0...1, step: 0.01,
                 reset: 0, format: "%.2f")
            Knob(title: "Echo time", value: $player.settings.echoTime, range: 0.05...1, step: 0.01,
                 reset: 0.3, format: "%.2f s")
        }
    }

    private var output: some View {
        card("Output") {
            Knob(title: "Preamp", value: $player.settings.preamp, range: -15...12, step: 0.5,
                 reset: 0, format: "%+.1f dB")
            Knob(title: "Treble", value: $player.settings.treble, range: -12...12, step: 0.5,
                 reset: 0, format: "%+.1f dB")
            Knob(title: "Balance (left / right)", value: $player.settings.balance, range: -1...1, step: 0.05,
                 reset: 0, format: "%+.2f")
            Toggle("Clean headroom (no clipping)", isOn: $player.settings.autoHeadroom)
            if player.settings.autoHeadroom && player.headroom > 0.1 {
                Text(String(format: "Level lowered %.1f dB to fit your boost. Turn your volume up.", player.headroom))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Toggle("Safety limiter", isOn: $player.settings.limiter)
        }
    }

    private func card<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline)
            content()
        }
        .padding()
        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 16))
    }

    private func label(_ f: Float) -> String {
        if f >= 1000 { return String(format: "%gk", f / 1000) }
        return String(format: "%g", f)
    }
}
