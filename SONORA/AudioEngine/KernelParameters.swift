//  KernelParameters.swift — maps the Swift model onto the kernel's plain C parameter block.
import Foundation

enum KernelParameters {
    struct Source { var index: Int; var settings: AppMixSettings; var preset: Preset? }

    static func strip(eq: EQSettings, effects fx: EffectsSettings, listeningAttenuation: Double = 0) -> SNStripParams {
        var s = SNStripParams()
        sn_strip_init(&s)
        s.eqEnabled = eq.enabled ? 1 : 0
        s.eqPreampDb = Float(eq.preamp)
        for ch in StereoChannel.allCases {
            for (i, b) in eq.bands(ch).prefix(EQBand.count).enumerated() {
                sn_strip_set_band(&s, Int32(ch.rawValue), Int32(i), Float(b.frequency), Float(b.gain), Float(b.q), b.enabled)
            }
        }
        s.levelerEnabled = fx.leveler.enabled ? 1 : 0; s.levelerTargetDb = Float(fx.leveler.target); s.levelerSpeed = Float(fx.leveler.speed); s.levelerMaxGainDb = Float(fx.leveler.maxGain)
        s.bassEnabled = fx.bass.enabled ? 1 : 0; s.bassGainDb = Float(fx.bass.gain); s.bassFrequency = Float(fx.bass.frequency)
        s.clarityEnabled = fx.clarity.enabled ? 1 : 0; s.clarityAmount = Float(fx.clarity.amount)
        s.trebleEnabled = fx.treble.enabled ? 1 : 0; s.trebleGainDb = Float(fx.treble.gain); s.trebleFrequency = Float(fx.treble.frequency)
        s.loudnessEnabled = fx.loudness.enabled ? 1 : 0; s.loudnessAmount = Float(fx.loudness.amount); s.listeningAttenuationDb = Float(listeningAttenuation)
        s.voiceEnabled = fx.voice.enabled ? 1 : 0; s.voiceHighPassHz = Float(fx.voice.highPass); s.voicePresenceDb = Float(fx.voice.presence)
        let c = fx.compressor
        s.compressorEnabled = c.enabled ? 1 : 0; s.compressorThresholdDb = Float(c.threshold); s.compressorRatio = Float(c.ratio)
        s.compressorAttackMs = Float(c.attack); s.compressorReleaseMs = Float(c.release); s.compressorMakeupDb = Float(c.makeup)
        s.nightEnabled = fx.night.enabled ? 1 : 0; s.nightAmount = Float(fx.night.amount)
        return s
    }

    static func build(sound: SoundProfile, master: MasterSettings, bypass: Bool, headphone: HeadphoneProfile?, sources: [Source] = [],
                      quality: AppSettings.Quality = .standard, lowCPU: Bool = false, listeningAttenuation: Double = 0) -> SNParams {
        var p = SNParams()
        sn_params_init(&p)
        p.bypass = bypass ? 1 : 0
        p.controlInterval = lowCPU ? 64 : (quality == .high ? 16 : quality == .standard ? 32 : 64)
        p.main = strip(eq: sound.eq, effects: sound.effects, listeningAttenuation: listeningAttenuation)

        for s in sources {
            let route: SNRoute
            switch s.settings.processing {
            case .main, .excluded: route = SN_ROUTE_MAIN
            case .direct: route = SN_ROUTE_DIRECT
            case .preset: route = s.preset == nil ? SN_ROUTE_MAIN : SN_ROUTE_OWN_STRIP
            }
            sn_params_set_source(&p, Int32(s.index), Float(s.settings.gain), s.settings.muted, route)
            if let preset = s.preset, s.settings.processing == .preset {
                var strip = strip(eq: preset.eq, effects: preset.effects ?? EffectsSettings(), listeningAttenuation: listeningAttenuation)
                sn_params_set_source_strip(&p, Int32(s.index), &strip)
            }
        }

        if sound.headphone.enabled, let hp = headphone {
            p.output.correctionEnabled = 1
            p.output.correctionPreampDb = Float(hp.preamp)
            p.output.correctionCount = Int32(min(hp.filters.count, Int(SN_MAX_CORRECTION)))
            for (i, f) in hp.filters.prefix(Int(SN_MAX_CORRECTION)).enumerated() {
                sn_output_set_correction(&p.output, Int32(i), f.kind.kernelType, Float(f.frequency), Float(f.gain), Float(f.q))
            }
        }
        p.output.convolutionMix = Float(sound.convolution.mix)
        let st = sound.effects.stereo
        p.output.stereoEnabled = st.enabled ? 1 : 0; p.output.midGainDb = Float(st.midGain); p.output.sideGainDb = Float(st.sideGain); p.output.monoBassHz = Float(st.monoBass)
        let sp = sound.spatial
        p.output.spatialEnabled = sp.enabled ? 1 : 0; p.output.speakerMode = sp.listening == .speakers ? 1 : 0
        p.output.width = Float(sp.width); p.output.crossfeed = Float(sp.crossfeed); p.output.surround = Float(sp.surround)
        p.output.ambience = lowCPU ? 0 : Float(sp.ambience)
        let ch = sound.channels
        p.output.mono = ch.mono ? 1 : 0; p.output.balance = Float(ch.balance); p.output.monitor = Int32(ch.monitor.rawValue)
        sn_output_set_channel_gain(&p.output, 0, Float(ch.leftGain)); sn_output_set_channel_gain(&p.output, 1, Float(ch.rightGain))
        p.output.masterGainDb = Float(master.gain <= MasterSettings.floor ? -160 : min(master.gain, master.maximum))
        p.output.masterMuted = master.muted ? 1 : 0
        p.output.limiterEnabled = master.limiter.enabled ? 1 : 0; p.output.limiterCeilingDb = Float(master.limiter.ceiling); p.output.limiterReleaseMs = Float(master.limiter.release)
        p.output.truePeak = quality == .high && !lowCPU ? 1 : 0
        return p
    }
}

extension CorrectionFilter.Kind {
    var kernelType: SNFilterType {
        switch self { case .peaking: SN_FILTER_PEAKING; case .lowShelf: SN_FILTER_LOW_SHELF; case .highShelf: SN_FILTER_HIGH_SHELF }
    }
}
