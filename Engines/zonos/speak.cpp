// Speaks with ZONOS3-Mini for Spaceleap. A program of its own: a fault in it can't close the app, and its memory is given back when it ends.
//
//   spaceleap-zonos <folder>
//
// Orders come in and sound goes out as described in Sources/AssistantCore/SpeechLine.swift (SpeechWire). A voice is "language:name:mood", where the
// name is a file in the folder's "voices" and the last part is how strongly the mood is steered, from -1 (sorry) to 1 (happy).
#include "zac.h"
#include "zonos3-laci.h"
#include "zonos3-sampler.h"
#include "zonos3-short-text.h"
#include "zonos3-steer.h"
#include "zonos3-text.h"
#include "zonos3.h"
#include "npy.h"

#include <atomic>
#include <cerrno>
#include <cmath>
#include <csignal>
#include <condition_variable>
#include <cstdio>
#include <cstring>
#include <deque>
#include <map>
#include <mutex>
#include <optional>
#include <string>
#include <thread>
#include <unistd.h>

namespace {

struct Order { uint32_t id; std::string voice, text; };
enum Kind : uint32_t { ready, sound, ended, failed };
constexpr uint32_t most = 1u << 20;
int answers = -1;

void write_all(const void * data, size_t size) {
    const char * at = static_cast<const char *>(data);
    while (size > 0) {
        const ssize_t done = write(answers, at, size);
        if (done < 0 && errno == EINTR) continue;
        // The app is gone.
        if (done <= 0) _exit(0);
        at += done;
        size -= (size_t) done;
    }
}

void answer(uint32_t id, Kind kind, const float * samples = nullptr, size_t count = 0) {
    // The app reads at most a megabyte at a time.
    do {
        const size_t now = std::min(count, (size_t) (most / sizeof(float)) / 2);
        const uint32_t head[3] = {id, kind, (uint32_t) (now * sizeof(float))};
        write_all(head, sizeof head);
        if (now > 0) write_all(samples, now * sizeof(float));
        samples += now;
        count -= now;
    } while (count > 0);
}

bool read_all(void * data, size_t size) {
    char * at = static_cast<char *>(data);
    while (size > 0) {
        const ssize_t done = read(STDIN_FILENO, at, size);
        if (done < 0 && errno == EINTR) continue;
        if (done <= 0) return false;
        at += done;
        size -= (size_t) done;
    }
    return true;
}

// 44,100 to 24,000 samples a second, piece by piece: 80 new samples for every 147, each a weighted sum of its neighbours.
class Resampler {
    static constexpr int up = 80, down = 147, reach = 44;
    std::vector<float> held = std::vector<float>(reach, 0.0f);
    int64_t first = -reach, next = 0;
    std::vector<float> weights;

public:
    Resampler() {
        const double cut = 0.96 * up / down;
        weights.resize((size_t) up * (2 * reach));
        for (int phase = 0; phase < up; ++phase) {
            double sum = 0;
            for (int tap = 0; tap < 2 * reach; ++tap) {
                const double x = tap - reach + 1 - (double) phase / up, w = 0.5 + 0.5 * std::cos(M_PI * x / reach);
                const double value = (std::abs(x) < 1e-9 ? 1 : std::sin(M_PI * cut * x) / (M_PI * cut * x)) * (std::abs(x) < reach ? w : 0);
                weights[(size_t) phase * 2 * reach + tap] = (float) value;
                sum += value;
            }
            for (int tap = 0; tap < 2 * reach; ++tap) weights[(size_t) phase * 2 * reach + tap] /= (float) sum;
        }
    }

    std::vector<float> feed(const float * samples, size_t count, bool is_last) {
        held.insert(held.end(), samples, samples + count);
        if (is_last) held.insert(held.end(), reach, 0.0f);
        std::vector<float> ready;
        for (;; ++next) {
            const int64_t place = next * down / up, start = place - reach + 1 - first;
            if (start + 2 * reach > (int64_t) held.size()) break;
            const float * weight = &weights[(size_t) (next * down % up) * 2 * reach];
            float sum = 0;
            for (int tap = 0; tap < 2 * reach; ++tap) sum += held[(size_t) (start + tap)] * weight[tap];
            ready.push_back(sum);
        }
        const int64_t keep = next * down / up - reach + 1 - first;
        if (keep > 0) {
            held.erase(held.begin(), held.begin() + std::min(keep, (int64_t) held.size()));
            first += keep;
        }
        return ready;
    }
};

// One or two words alone make the model babble. Its makers' cure: a pause and a whole sentence follow them, and the sound is cut where the reading
// reaches that sentence. Returns the place of its first token among the text's, or nothing when the text is long enough by itself.
std::optional<int> with_company(const zonos3_tokenizer & tok, const std::string & language, std::string & text) {
    const auto & rules = zonos3_short::registry();
    const auto filler = rules.fillers.find(language);
    if (filler == rules.fillers.end() || tok.pause_ids.empty()) return std::nullopt;
    int words = 0;
    bool in_word = false;
    for (char32_t c : utf8_to_u32(text)) {
        words += !is_py_space(c) && !in_word;
        in_word = !is_py_space(c);
    }
    std::vector<int32_t> own, extra, before;
    std::string why;
    // One word more than its makers use: three were still unsteady.
    if (words > rules.max_words + 1 || !zonos3_payload_ids(tok, text, own, why) || !zonos3_payload_ids(tok, filler->second, extra, why) || own.empty() ||
        own.size() * rules.max_ratio[1] > extra.size() * rules.max_ratio[0] || !zonos3_payload_ids(tok, text + rules.pause_marker, before, why)) return std::nullopt;
    text += rules.pause_marker + filler->second;
    // The text begins with a mark of its own.
    return (int) before.size() + 1;
}

// Writes speech for a prompt row by row, and watches which word is being read. Where words are skipped, repeated or made up it goes back and tries again.
// `on_rows` gets every row that is final.
bool generate(const zonos3_model & model, zonos3_batch_ctx & state, const zonos3_prompt & prompt, const zonos3_steering & mood, const zonos3_laci::LaciHeads & heads,
              std::optional<int> company, uint32_t seed, int longest, int & end, const std::function<bool(const std::vector<int32_t> &)> & on_row) {
    const int books = (int) model.hp.n_codebooks, wide = books + 1, base = prompt.n_rows - prompt.prefill_frames;
    std::vector<float> ids(prompt.ids.begin(), prompt.ids.end()), logits((size_t) model.hp.audio_vocab * books);
    zonos3_slot slot;
    slot.index = 0;
    slot.active = true;
    slot.n_past = prompt.n_rows;
    slot.prefill = prompt.prefill_frames;
    int start = -1, length = 0;
    if (!zonos3_locate_text_span(model, prompt.ids.data(), prompt.n_rows, start, length) || length > state.features.probe_max_text) return false;
    for (const auto & head : heads.heads) slot.probe.heads.push_back({head.layer, head.head});
    slot.probe.text_start = start;
    slot.probe.text_len = length;

    zonos3_laci::SessionParams params;
    params.heads = heads;
    for (int row = base; row < prompt.n_rows; ++row) params.prefill_rows.emplace_back(prompt.ids.begin() + (size_t) row * wide, prompt.ids.begin() + (size_t) (row + 1) * wide);
    params.seed = seed;
    params.max_tokens = longest;
    params.n_codebooks = books;
    params.condition_values = std::vector<int>(prompt.cond.buckets.begin(), prompt.cond.buckets.end());
    params.short_text = company;
    zonos3_laci::LaciSession session(std::move(params));
    zonos3_laci::ProbeControl probe;
    probe.text_len = length;
    auto look = [&](const std::optional<zonos3_laci::Windows> & mask) {
        slot.probe.windows.clear();
        if (mask) for (const auto & w : *mask) slot.probe.windows.push_back({w.head.layer, w.head.head, w.lo, w.hi});
    };
    look(session.probe_mask());
    auto hand_over = [&](zonos3_laci::RowRange rows) {
        for (int row = rows.begin; row < rows.end; ++row) if (!on_row(session.stream()[row])) return false;
        return true;
    };
    auto sampler = [&](uint32_t now) { zonos3_sampling sampling; sampling.seed = now; return std::make_unique<zonos3_sampler>(sampling, model.hp); };
    auto dice = sampler(seed);
    int history = 0, limit = longest;
    if (!zonos3_batch_slot_prefill(state, 0, ids.data(), prompt.n_rows, prompt.cond, logits.data())) return false;
    bool has_reading = false;
    for (;;) {
        if (has_reading) {
            session.on_step(probe, slot.step, slot.readout.argmax, (double) slot.readout.centroid);
            look(probe.mask);
        }
        std::vector<int32_t> ignored;
        dice->stop_bias = (float) session.stop_boost();
        zonos3_slot_sample(model, slot, *dice, logits.data(), ignored, limit, {});
        std::optional<int> over;
        if (slot.eos_frame >= 0) over = std::max(0, slot.eos_frame - session.attempt_start());
        session.append(slot.next_ids, over);
        if (probe.stop) slot.done = true;
        if (!slot.done) {
            if (!hand_over(session.drain())) return true;
        } else {
            const auto again = session.finish_attempt();
            if (!again) {
                const bool goes_on = hand_over(session.drain(true));
                end = session.end() && session.end()->second ? *session.end()->second : -1;
                return goes_on || true;
            }
            const auto & stream = session.stream();
            ids.resize((size_t) base * wide);
            for (int row = 0; row < again->n_rows; ++row) for (int k = 0; k < wide; ++k) ids.push_back((float) stream[row][k]);
            zonos3_conditioning cond = prompt.cond;
            if (again->condition_values) cond.buckets.assign(again->condition_values->begin(), again->condition_values->end());
            slot.done = false;
            slot.step = 0;
            slot.eos_frame = slot.countdown = -1;
            slot.n_past = base + again->n_rows;
            slot.prefill = again->n_rows;
            slot.next_ids.clear();
            look(session.probe_mask());
            probe.mask.reset();
            probe.stop = has_reading = false;
            history = again->history_rows;
            limit = again->max_tokens;
            dice = sampler((uint32_t) again->seed.value_or(seed));
            for (int row = prompt.prefill_frames; row < again->n_rows; ++row) dice->accept(std::vector<int>(stream[row].begin(), stream[row].begin() + books));
            dice->generated = 0;
            if (!zonos3_batch_slot_prefill(state, 0, ids.data(), slot.n_past, cond, logits.data()) || !hand_over(session.drain())) return false;
            continue;
        }
        if (mood.hidden_active()) mood.delta_at(history + slot.step, slot.steer);
        if (!zonos3_batch_step(state, {&slot})) return false;
        std::memcpy(logits.data(), zonos3_batch_slot_logits(state, 0), logits.size() * sizeof(float));
        has_reading = true;
    }
}

} // namespace

int main(int argc, char ** argv) {
    if (argc < 2) return 1;
    // Nothing but answers may get into the pipe, and the engine prints as it goes.
    answers = dup(STDOUT_FILENO);
    dup2(STDERR_FILENO, STDOUT_FILENO);
    signal(SIGPIPE, SIG_IGN);

    std::mutex lock;
    std::condition_variable news;
    std::deque<Order> orders;
    std::atomic<uint32_t> dropped{0};
    std::thread([&] {
        uint32_t head[3];
        while (read_all(head, sizeof head) && head[1] <= most && head[2] <= most) {
            Order order{head[0], std::string(head[1], 0), std::string(head[2], 0)};
            if (!read_all(order.voice.data(), head[1]) || !read_all(order.text.data(), head[2])) break;
            // Without a text, everything up to that number is no longer wanted.
            if (order.text.empty()) { if (order.id > dropped) dropped = order.id; continue; }
            { std::lock_guard<std::mutex> hold(lock); orders.push_back(std::move(order)); }
            news.notify_one();
        }
        // The app closed the pipe or is gone.
        _exit(0);
    }).detach();

    const std::string folder = argv[1];
    zonos3_model model;
    zac_model decoder;
    zonos3_steer_bundle moods;
    std::string problem;
    if (!zonos3_model_load(model, (folder + "/backbone-ptq-edit.gguf").c_str(), true) || !zac_load(decoder, (folder + "/zac-keep2.gguf").c_str(), true) ||
        !zonos3_steer_load(moods, (folder + "/steer.gguf").c_str(), model, problem)) {
        answer(0, failed);
        _exit(1);
    }
    if (argc > 2 && std::string(argv[2]) == "--moods") for (const auto & one : moods.dirs) fprintf(stderr, "%s%s\n", one.id.c_str(), one.hidden ? " hidden" : "");
    std::map<std::string, std::vector<float>> voices;

    zonos3_batch_ctx state;
    zonos3_batch_features features;
    features.probe_max_text = 1024;
    if (!zonos3_batch_init(state, model, 1, 3072, moods.sources, features)) { answer(0, failed); _exit(1); }
    std::map<std::string, zonos3_laci::LaciHeads> readers;

    // Returns false when it can't be read. Sound that is no longer wanted ends it early.
    auto speak = [&](const Order & order, bool is_silent) {
        const size_t one = order.voice.find(':'), two = order.voice.find(':', one + 1);
        if (one == std::string::npos || two == std::string::npos) return false;
        const std::string language = order.voice.substr(0, one), name = order.voice.substr(one + 1, two - one - 1);
        if ((name + language).find('/') != std::string::npos) return false;
        if (!readers.count(language)) readers[language] = zonos3_laci::LaciHeads::load(folder + "/reading/zonos3_mini_heads_" + language + ".json");
        auto & saved = voices[name];
        if (saved.empty()) {
            std::vector<int64_t> shape;
            if (!npy::load_f32((folder + "/voices/" + name + ".npy").c_str(), saved, shape) || saved.size() != model.hp.speaker_dim) { saved.clear(); return false; }
        }
        std::vector<float> voice = saved;
        const double mood = std::strtod(order.voice.c_str() + two + 1, nullptr);
        std::map<std::string, double> controls;
        if (const char * custom = getenv("ZONOS_CONTROLS")) {
            for (const char * at = custom; *at;) { const char * is = strchr(at, '='); if (!is) break; char * end; const double dose = strtod(is + 1, &end); controls[std::string(at, is)] = dose; at = *end ? end + 1 : end; }
        } else if (std::abs(mood) > 0.05) controls = {{"mood.valence", mood}, {"mood.arousal", mood}};
        zonos3_steering steering;
        std::string why;
        std::optional<zonos3_steer_release_frames> release;
        if (!controls.empty() && (!zonos3_steer_request_release(&moods, NAN, NAN, NAN, ZONOS3_FRAME_RATE, release, why) ||
            !zonos3_steer_resolve(moods, controls, {}, (int) utf8_length(order.text), ZONOS3_STEER_FRAMES_PER_CHAR, &voice, steering, why, release ? &*release : nullptr))) {
            fprintf(stderr, "mood: %s\n", why.c_str());
            steering = {};
        }
        zonos3_prompt_options options;
        options.speaker_embedding = voice.data();
        std::string text = order.text;
        const auto company = with_company(model.tok, language, text);
        zonos3_prompt prompt;
        if (!zonos3_build_prompt(model, text, options, prompt)) return false;

        const int books = (int) model.hp.n_codebooks, lead = prompt.prefill_frames, size = zac_samples_per_frame(decoder);
        std::vector<int32_t> codes;
        zac_stream stream;
        Resampler resampler;
        const float gain = zac_output_gain(decoder, -1);
        size_t skip = (size_t) lead * size;
        bool is_fine = true;
        auto is_wanted = [&] { return dropped < order.id || order.id == 0; };
        auto pass = [&](std::vector<float> & audio, bool is_last) {
            const size_t left = std::min(skip, audio.size());
            skip -= left;
            for (float & sample : audio) sample *= gain;
            zonos3_soft_limit(audio.data(), audio.size());
            const auto ready = resampler.feed(audio.data() + left, audio.size() - left, is_last);
            if (!is_silent && !ready.empty() && is_wanted()) answer(order.id, sound, ready.data(), ready.size());
            audio.clear();
        };
        // The codebooks of a moment arrive one row after another, so the last rows can't be heard yet. The first sound comes after a third of a second
        // of speech, and then half a second at a time, which leaves the graphics chip time to get ahead.
        auto on_row = [&](const std::vector<int32_t> & row) {
            codes.insert(codes.end(), row.begin(), row.begin() + books);
            const int rows = (int) codes.size() / books, whole = rows - (books - 1);
            if (whole - stream.n_done >= (stream.n_done <= lead ? lead + 5 : 8)) {
                std::vector<float> audio;
                is_fine = zac_stream_decode(decoder, stream, codes.data(), rows, whole, audio);
                pass(audio, false);
            }
            return is_fine && is_wanted();
        };
        // The same words always sound the same.
        uint32_t seed = 7;
        if (const char * other = getenv("ZONOS_SEED")) seed = (uint32_t) atoi(other);
        int eos = -1;
        // Nobody needs more than 12 bytes of text for a moment of speech, so a voice that runs away is stopped.
        const int longest = std::min(1800, 90 + (int) (text.size() * 15 / 8));
        if (!generate(model, state, prompt, steering, readers[language], company, seed, longest, eos, on_row)) return false;
        if (!is_wanted()) return true;
        const int rows = (int) codes.size() / books, whole = eos >= 0 ? std::min(eos, rows) : rows - (books - 1);
        std::vector<float> audio;
        if (whole > stream.n_done) is_fine = is_fine && zac_stream_decode(decoder, stream, codes.data(), rows, whole, audio);
        is_fine = is_fine && zac_stream_flush(decoder, stream, audio);
        pass(audio, true);
        return is_fine;
    };

    // The first words prepare the graphics chip, which would otherwise delay the first reply.
    try { if (!speak({0, "hi:Ananya:0", "नमस्ते, आप कैसे हैं? आज मौसम बहुत अच्छा है।"}, true)) throw std::runtime_error("it stays silent"); }
    catch (const std::exception & error) { fprintf(stderr, "voice: %s\n", error.what()); answer(0, failed); _exit(1); }
    answer(0, ready);
    for (;;) {
        Order order;
        {
            std::unique_lock<std::mutex> hold(lock);
            news.wait(hold, [&] { return !orders.empty(); });
            order = std::move(orders.front());
            orders.pop_front();
        }
        if (dropped >= order.id) continue;
        bool is_fine = false;
        try { is_fine = speak(order, false); } catch (const std::exception & error) { fprintf(stderr, "voice: %s\n", error.what()); }
        if (dropped < order.id) answer(order.id, is_fine ? ended : failed);
    }
}
