//  PluginChain.cpp
#include "PluginChain.h"
#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstring>
#include <vector>

struct SNPluginNode {
    AudioUnit unit = nullptr;
    int maxFrames = 0;
    std::vector<float> in[2], out[2];
    std::atomic<bool> bypass{false};
    std::atomic<OSStatus> error{noErr};
    float wet = 1;
    double sampleTime = 0;

    static OSStatus pull(void *ref, AudioUnitRenderActionFlags *, const AudioTimeStamp *, UInt32, UInt32 frames, AudioBufferList *io) {
        auto *n = static_cast<SNPluginNode *>(ref);
        for (UInt32 c = 0; c < io->mNumberBuffers; ++c) {
            float *src = n->in[std::min<UInt32>(c, 1)].data();
            if (!io->mBuffers[c].mData) io->mBuffers[c].mData = src;
            else std::memcpy(io->mBuffers[c].mData, src, std::min<size_t>(io->mBuffers[c].mDataByteSize, frames * sizeof(float)));
        }
        return noErr;
    }

    void render(float *l, float *r, int n) {
        const float target = bypass.load(std::memory_order_relaxed) ? 0.f : 1.f;
        if (target == 0 && wet == 0) return;
        if (n > maxFrames) return;
        std::memcpy(in[0].data(), l, (size_t)n * sizeof(float)); std::memcpy(in[1].data(), r, (size_t)n * sizeof(float));
        struct { AudioBufferList list; AudioBuffer second; } abl;
        abl.list.mNumberBuffers = 2;
        AudioBuffer *b = abl.list.mBuffers;
        for (int c = 0; c < 2; ++c) b[c] = {1, (UInt32)((size_t)n * sizeof(float)), out[c].data()};
        AudioTimeStamp ts{}; ts.mSampleTime = sampleTime; ts.mFlags = kAudioTimeStampSampleTimeValid; sampleTime += n;
        AudioUnitRenderActionFlags flags = 0;
        const OSStatus e = AudioUnitRender(unit, &flags, &ts, 0, (UInt32)n, &abl.list);
        if (e != noErr) { error.store(e, std::memory_order_relaxed); return; }      // a failing plugin passes audio through
        const float *ol = static_cast<const float *>(b[0].mData), *or_ = static_cast<const float *>(b[1].mData);
        if (!ol || !or_) return;
        const float step = std::clamp((target - wet) , -0.02f, 0.02f);
        for (int i = 0; i < n; ++i) {
            if (wet != target) { wet += step; if ((step > 0) == (wet > target)) wet = target; }
            l[i] = in[0][(size_t)i] + wet * (ol[i] - in[0][(size_t)i]); r[i] = in[1][(size_t)i] + wet * (or_[i] - in[1][(size_t)i]);
        }
    }
};

struct SNPluginChain { std::vector<SNPluginNode *> nodes; };

OSStatus sn_plugin_node_prepare(SNPluginNode *n, double fs, int maxFrames) {
    AudioUnitUninitialize(n->unit);
    AudioStreamBasicDescription f{};
    f.mSampleRate = fs; f.mFormatID = kAudioFormatLinearPCM; f.mFormatFlags = kAudioFormatFlagsNativeFloatPacked | kAudioFormatFlagIsNonInterleaved;
    f.mBytesPerPacket = f.mBytesPerFrame = 4; f.mFramesPerPacket = 1; f.mChannelsPerFrame = 2; f.mBitsPerChannel = 32;
    const auto frames = (UInt32)maxFrames;
    OSStatus e = AudioUnitSetProperty(n->unit, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0, &frames, sizeof frames);
    if (!e) e = AudioUnitSetProperty(n->unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, &f, sizeof f);
    if (!e) e = AudioUnitSetProperty(n->unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 0, &f, sizeof f);
    AURenderCallbackStruct cb{SNPluginNode::pull, n};
    if (!e) e = AudioUnitSetProperty(n->unit, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0, &cb, sizeof cb);
    if (!e) e = AudioUnitInitialize(n->unit);
    n->maxFrames = maxFrames; n->sampleTime = 0;
    for (auto &v : n->in) v.assign((size_t)maxFrames, 0);
    for (auto &v : n->out) v.assign((size_t)maxFrames, 0);
    return e;
}
SNPluginNode *sn_plugin_node_create(AudioUnit unit, double fs, int maxFrames, OSStatus *error) {
    auto *n = new SNPluginNode(); n->unit = unit;
    const OSStatus e = sn_plugin_node_prepare(n, fs, maxFrames);
    if (error) *error = e;
    if (e) { delete n; return nullptr; }
    return n;
}
void sn_plugin_node_destroy(SNPluginNode *n) { if (n) { AudioUnitUninitialize(n->unit); delete n; } }
void sn_plugin_node_set_bypass(SNPluginNode *n, bool b) { n->bypass.store(b); }
OSStatus sn_plugin_node_take_error(SNPluginNode *n) { return n->error.exchange(noErr); }
double sn_plugin_node_latency(const SNPluginNode *n) {
    Float64 v = 0; UInt32 size = sizeof v;
    return AudioUnitGetProperty(n->unit, kAudioUnitProperty_Latency, kAudioUnitScope_Global, 0, &v, &size) == noErr ? v : 0;
}
SNPluginChain *sn_plugin_chain_create(SNPluginNode *const *nodes, int count) { auto *c = new SNPluginChain(); c->nodes.assign(nodes, nodes + count); return c; }
void sn_plugin_chain_destroy(SNPluginChain *c) { delete c; }
void sn_plugin_chain_render(void *chain, float *l, float *r, int n) { for (auto *node : static_cast<SNPluginChain *>(chain)->nodes) node->render(l, r, n); }
