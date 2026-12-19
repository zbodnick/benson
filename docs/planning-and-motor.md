# Planning during execution

Benson already streams proposed steps while one serial runner operates the
desktop. The new lookahead gives that stream a bounded local planning path.
For example, while a click is running, `type_text` can be classified for paste
vs Unicode, checked for sensitive content and split into safe key chunks. A
late text step can wake the generic click wait immediately. **Focus must still
be confirmed** at the clicked point; the payload plan knows nothing about the
destination. The non-streaming batch uses the same one-slot policy.

The runner consumes only ready, same-position plans; the injector compares
exact UTF-8 bytes. A miss runs the normal path without waiting. Stop, failure
and steering discard pending work. Only the serial executor may prompt,
access the clipboard, validate live targets or issue input. Promotion applies
web-origin policy before releasing any buffered steps. If a provider fails
after execution began, don't replay even if the first step never returned.

This is **not** an extra model call predicting the next screen. That would add
cost and can reason about a state that never occurs. Compare `lookaheadUsed`
to `lookaheadStarted`, elapsed time and CPU on click → short text, long paste
and correction tests in [the lab](performance-lab.md). Neither a cache hit
nor a faster plan by itself establishes a faster verified interaction.

## OpenSkydive and Apple Silicon decision

OpenSkydive's [coordinator](https://github.com/approximatelabs/OpenSkydive/blob/65842d9789867c96bf34caeca557e84c27cafc55/affordance/openskydive.tsx#L2357-L2443)
separates goal changes, observations and motor authority; its [Mac executor](https://github.com/approximatelabs/OpenSkydive/blob/65842d9789867c96bf34caeca557e84c27cafc55/macos/Sources/SkydiveCore/Executor.swift#L57-L105)
checks for interruption between slices and releases held inputs. These are
useful control patterns independent of model choice. The [native client](https://github.com/approximatelabs/OpenSkydive/blob/65842d9789867c96bf34caeca557e84c27cafc55/macos/README.md)
still sends frames to a Linux/NVIDIA server; the [three-lane demo](https://github.com/approximatelabs/OpenSkydive/blob/65842d9789867c96bf34caeca557e84c27cafc55/affordance/README.md)
is a separate X11 setup. Their inference timings are not Mac end-to-end
latency. Their [code license](https://github.com/approximatelabs/OpenSkydive/blob/65842d9789867c96bf34caeca557e84c27cafc55/README.md#license-and-credits)
does not grant the weights on the same terms.

1. **Default:** native actions, Accessibility, DOM and Vision OCR. They can
   inspect the actual control or verify the effect; a screenshot alone cannot.
2. **First experiment:** replay redacted, consented crops offline. Compare
   existing OCR/AX with [Qwen3-VL-2B-Instruct](https://github.com/QwenLM/Qwen3-VL)
   for *grounding only*. [MLX Swift LM](https://github.com/ml-explore/mlx-swift-lm/blob/main/Libraries/MLXVLM/VLMModelFactory.swift)
   has a Qwen3-VL implementation and a 4B quantized example. Check the exact
   checkpoint, processor, deployment target and license before integration.
   Neither model is a drop-in replacement for a trained temporal motor.
3. **Decision gate:** evaluate absent targets, tiny controls, changed layouts,
   Retina scaling, occlusion, moving targets and UI text that looks like a
   command. Measure correct localization, false positives, abstention, warm
   and cold p95, memory pressure, energy and contention with local speech.
   Keep output advisory until it beats the native fallback on misses without
   increasing false actions. No new model dependency, downloads, raw frame
   export or remote motor service is enabled by this change.
