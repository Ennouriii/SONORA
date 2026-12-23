//  PluginChain.h — renders a list of initialised Audio Units in place on the audio thread.
#ifndef SONORA_PLUGIN_CHAIN_H
#define SONORA_PLUGIN_CHAIN_H

#include <AudioToolbox/AudioToolbox.h>
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct SNPluginNode SNPluginNode;
typedef struct SNPluginChain SNPluginChain;

/// Configures `unit` for stereo Float32 at `sampleRate` and initialises it. NULL on failure (see `error`).
/// The caller keeps the unit alive until after the node is destroyed.
SNPluginNode *sn_plugin_node_create(AudioUnit unit, double sampleRate, int maxFrames, OSStatus *error);
/// Re-initialises for a new format. Only while no chain containing the node is rendering.
OSStatus sn_plugin_node_prepare(SNPluginNode *node, double sampleRate, int maxFrames);
void sn_plugin_node_destroy(SNPluginNode *node);
void sn_plugin_node_set_bypass(SNPluginNode *node, bool bypass);
/// Last non-zero render error since the previous call, or noErr.
OSStatus sn_plugin_node_take_error(SNPluginNode *node);
double sn_plugin_node_latency(const SNPluginNode *node);

SNPluginChain *sn_plugin_chain_create(SNPluginNode *const *nodes, int count);
void sn_plugin_chain_destroy(SNPluginChain *chain);
/// Matches SNInsertRender.
void sn_plugin_chain_render(void *chain, float *left, float *right, int frames);

#ifdef __cplusplus
}
#endif
#endif
