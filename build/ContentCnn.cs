using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Text;

namespace CacheSluice
{
    /// <summary>Result of one (experimental, advisory) KB content-CNN inference.</summary>
    public sealed class ContentPrediction
    {
        public bool Ok;
        public bool Neutral;
        public string Error;
        public string ModelVersion;
        public string ContentClass;   // cache_artifact | unknown | user_data
        public string Safety;         // clean | review | block
        public double ClassConfidence;
        public double SafetyConfidence;
        public double CleanScore;     // p_avg(clean): higher = more cache-like / safer to clean
        public double BlockProbability;
        public double ReviewProbability;
        public double[] ClassProbs;
        public double[] SafetyProbs;
        public double[] AvgProbs;
        public double LatencyMs;
        public int SampledBytes;
    }

    internal sealed class CnnLayer
    {
        public string Name;
        public string Kind;
        public int[] Shape;
        public int Stride;
        public int Pad;
        public int Groups;
        public bool Relu;
        public float[] W;
        public float[] Bias;
    }

    internal sealed class LoadedModel
    {
        public bool Ok;
        public string Error;
        public string ModelVersion;
        public string Architecture;
        public float CleanThreshold;
        public float BlockThreshold;
        public CnnLayer[] Layers;
        public CnnLayer HeadClass;
        public CnnLayer HeadSafety;
        public string FilePath;
    }

    /// <summary>
    /// Pure C# in-process inference for the KB-level content CNN
    /// (config/cache-content-cnn.json). No network, no external runtime.
    /// Missing/corrupt/incompatible models degrade to a neutral prediction and
    /// never throw into the scan path.
    /// </summary>
    public static class ContentCnn
    {
        public const int SampleBytes = 4096;
        public const int BlockBytes = 1024;
        public const int ImageW = 64;
        public const int ImageH = 64;
        private static readonly string[] ExpectedClassLabels = { "cache_artifact", "unknown", "user_data" };
        private static readonly string[] ExpectedSafetyLabels = { "clean", "review", "block" };
        private static readonly string[] ExpectedLayers =
        {
            "conv1", "dw2", "pw2", "dw3", "pw3", "dw4", "pw4", "head_class", "head_safety"
        };
        private static readonly object CacheLock = new object();
        private static readonly Dictionary<string, LoadedModel> ModelCache = new Dictionary<string, LoadedModel>();

        // ------------------------------------------------------------------
        // Sampling: must match ml/content_common.py sample_bytes() exactly.
        // ------------------------------------------------------------------
        public static byte[] SampleFileBytes(string path)
        {
            byte[] buf = new byte[SampleBytes];
            using (FileStream fs = new FileStream(path, FileMode.Open, FileAccess.Read,
                FileShare.ReadWrite | FileShare.Delete, 4096, FileOptions.RandomAccess))
            {
                long size = fs.Length;
                if (size <= SampleBytes)
                {
                    int want = (int)size;
                    int got = 0;
                    while (got < want)
                    {
                        int n = fs.Read(buf, got, want - got);
                        if (n <= 0) break;
                        got += n;
                    }
                    return buf;
                }
                long span = size - BlockBytes;
                long[] offs = { 0L, span / 3L, (2L * span) / 3L, size - BlockBytes };
                for (int b = 0; b < 4; b++)
                {
                    fs.Position = offs[b];
                    int got = 0;
                    int baseIdx = b * BlockBytes;
                    while (got < BlockBytes)
                    {
                        int n = fs.Read(buf, baseIdx + got, BlockBytes - got);
                        if (n <= 0) break;
                        got += n;
                    }
                }
            }
            return buf;
        }

        // ------------------------------------------------------------------
        // Model loading (cached by path + last-write ticks)
        // ------------------------------------------------------------------
        private static LoadedModel Failure(string error, string version)
        {
            LoadedModel m = new LoadedModel();
            m.Ok = false;
            m.Error = error;
            m.ModelVersion = version ?? "";
            return m;
        }

        internal static LoadedModel LoadModel(string modelPath)
        {
            if (string.IsNullOrEmpty(modelPath)) return Failure("model-missing", "");
            string full;
            try { full = Path.GetFullPath(modelPath); } catch { return Failure("model-invalid-path", ""); }
            string stamp;
            try
            {
                if (!File.Exists(full)) return Failure("model-missing", "");
                stamp = File.GetLastWriteTimeUtc(full).Ticks.ToString(CultureInfo.InvariantCulture);
            }
            catch { return Failure("model-missing", ""); }
            string key = full + "|" + stamp;
            lock (CacheLock)
            {
                LoadedModel cached;
                if (ModelCache.TryGetValue(key, out cached)) return cached;
            }
            LoadedModel loaded;
            try
            {
                string text = File.ReadAllText(full, Encoding.UTF8);
                loaded = ParseModel(text, full);
            }
            catch (Exception ex)
            {
                loaded = Failure("model-load-error: " + ex.Message, "");
            }
            lock (CacheLock) { ModelCache[key] = loaded; }
            return loaded;
        }

        private static bool TryGet(Dictionary<string, object> d, string key, out object value)
        {
            value = null;
            return d != null && d.TryGetValue(key, out value) && value != null;
        }

        private static double ToDouble(object o, double fallback)
        {
            if (o is double) return (double)o;
            if (o is string)
            {
                double v;
                if (double.TryParse((string)o, NumberStyles.Float, CultureInfo.InvariantCulture, out v)) return v;
            }
            return fallback;
        }

        private static int ToInt(object o, int fallback)
        {
            if (o is double) return (int)Math.Round((double)o);
            return fallback;
        }

        private static bool ToBool(object o, bool fallback)
        {
            if (o is bool) return (bool)o;
            return fallback;
        }

        private static LoadedModel ParseModel(string text, string fullPath)
        {
            object rootObj = MiniJson.Parse(text);
            Dictionary<string, object> root = rootObj as Dictionary<string, object>;
            if (root == null) return Failure("model-incompatible: root is not an object", "");
            string version = "";
            object vObj;
            if (root.TryGetValue("modelVersion", out vObj) && vObj is string) version = (string)vObj;
            int schema = ToInt(root.ContainsKey("schemaVersion") ? root["schemaVersion"] : null, -1);
            if (schema != 1) return Failure("model-incompatible: schemaVersion", version);
            string arch = (root.ContainsKey("architecture") && root["architecture"] is string) ? (string)root["architecture"] : "";
            if (arch != "ds-conv-v1") return Failure("model-incompatible: architecture", version);
            if (ToInt(root.ContainsKey("inputBytes") ? root["inputBytes"] : null, -1) != SampleBytes ||
                ToInt(root.ContainsKey("inputHeight") ? root["inputHeight"] : null, -1) != ImageH ||
                ToInt(root.ContainsKey("inputWidth") ? root["inputWidth"] : null, -1) != ImageW)
                return Failure("model-incompatible: input shape", version);
            object labelsObj;
            if (!TryGet(root, "labels", out labelsObj)) return Failure("model-incompatible: labels", version);
            Dictionary<string, object> labels = labelsObj as Dictionary<string, object>;
            List<object> clsLabels = (labels != null && labels.ContainsKey("class")) ? labels["class"] as List<object> : null;
            List<object> safLabels = (labels != null && labels.ContainsKey("safety")) ? labels["safety"] as List<object> : null;
            if (clsLabels == null || safLabels == null || clsLabels.Count != 3 || safLabels.Count != 3)
                return Failure("model-incompatible: label count", version);
            for (int i = 0; i < 3; i++)
            {
                if (!(clsLabels[i] is string) || (string)clsLabels[i] != ExpectedClassLabels[i] ||
                    !(safLabels[i] is string) || (string)safLabels[i] != ExpectedSafetyLabels[i])
                    return Failure("model-incompatible: label order", version);
            }
            float cleanTh = 0.70f, blockTh = 0.70f;
            object thObj;
            if (TryGet(root, "thresholds", out thObj))
            {
                Dictionary<string, object> th = thObj as Dictionary<string, object>;
                if (th != null)
                {
                    cleanTh = (float)ToDouble(th.ContainsKey("clean") ? th["clean"] : null, 0.70);
                    blockTh = (float)ToDouble(th.ContainsKey("block") ? th["block"] : null, 0.70);
                }
            }
            if (!(cleanTh > 0.0f && cleanTh < 1.0f) || !(blockTh > 0.0f && blockTh < 1.0f))
                return Failure("model-incompatible: thresholds", version);
            object layersObj;
            if (!TryGet(root, "layers", out layersObj)) return Failure("model-incompatible: layers", version);
            List<object> layersList = layersObj as List<object>;
            if (layersList == null || layersList.Count != ExpectedLayers.Length)
                return Failure("model-incompatible: layer count", version);
            CnnLayer[] layers = new CnnLayer[layersList.Count];
            for (int li = 0; li < layersList.Count; li++)
            {
                Dictionary<string, object> ld = layersList[li] as Dictionary<string, object>;
                if (ld == null) return Failure("model-incompatible: layer object", version);
                string name = (ld.ContainsKey("name") && ld["name"] is string) ? (string)ld["name"] : "";
                if (name != ExpectedLayers[li]) return Failure("model-incompatible: layer name " + li, version);
                string kind = (ld.ContainsKey("kind") && ld["kind"] is string) ? (string)ld["kind"] : "";
                bool expectLinear = li >= 7;
                if ((expectLinear && kind != "linear") || (!expectLinear && kind != "conv"))
                    return Failure("model-incompatible: layer kind " + name, version);
                CnnLayer layer = new CnnLayer();
                layer.Name = name;
                layer.Kind = kind;
                layer.Stride = Math.Max(1, ToInt(ld.ContainsKey("stride") ? ld["stride"] : null, 1));
                layer.Pad = Math.Max(0, ToInt(ld.ContainsKey("pad") ? ld["pad"] : null, 0));
                layer.Groups = Math.Max(1, ToInt(ld.ContainsKey("groups") ? ld["groups"] : null, 1));
                layer.Relu = ToBool(ld.ContainsKey("relu") ? ld["relu"] : null, false);
                List<object> shape = ld.ContainsKey("shape") ? ld["shape"] as List<object> : null;
                if (shape == null || (expectLinear ? shape.Count != 2 : shape.Count != 4))
                    return Failure("model-incompatible: layer shape " + name, version);
                layer.Shape = new int[shape.Count];
                long count = 1;
                for (int i = 0; i < shape.Count; i++)
                {
                    layer.Shape[i] = ToInt(shape[i], -1);
                    if (layer.Shape[i] <= 0) return Failure("model-incompatible: layer shape " + name, version);
                    count *= layer.Shape[i];
                    if (count > 4000000) return Failure("model-incompatible: layer too large " + name, version);
                }
                float scale = (float)ToDouble(ld.ContainsKey("scale") ? ld["scale"] : null, 0.0);
                if (!(scale > 0.0f) || float.IsInfinity(scale) || float.IsNaN(scale))
                    return Failure("model-incompatible: scale " + name, version);
                string wB64 = (ld.ContainsKey("weights") && ld["weights"] is string) ? (string)ld["weights"] : "";
                byte[] raw;
                try { raw = Convert.FromBase64String(wB64); } catch { return Failure("model-incompatible: weights " + name, version); }
                if ((long)raw.Length != count) return Failure("model-incompatible: weight count " + name, version);
                layer.W = new float[raw.Length];
                for (int i = 0; i < raw.Length; i++) layer.W[i] = (float)((sbyte)raw[i]) * scale;
                List<object> bias = ld.ContainsKey("bias") ? ld["bias"] as List<object> : null;
                if (bias == null || bias.Count != layer.Shape[0])
                    return Failure("model-incompatible: bias " + name, version);
                layer.Bias = new float[bias.Count];
                for (int i = 0; i < bias.Count; i++) layer.Bias[i] = (float)ToDouble(bias[i], 0.0);
                layers[li] = layer;
            }
            LoadedModel model = new LoadedModel();
            model.Ok = true;
            model.Error = "";
            model.ModelVersion = version;
            model.Architecture = arch;
            model.CleanThreshold = cleanTh;
            model.BlockThreshold = blockTh;
            model.Layers = layers;
            model.HeadClass = layers[7];
            model.HeadSafety = layers[8];
            model.FilePath = fullPath;
            return model;
        }

        // ------------------------------------------------------------------
        // Inference
        // ------------------------------------------------------------------
        private static ContentPrediction NeutralPrediction(LoadedModel model, bool neutral, string reason)
        {
            ContentPrediction p = new ContentPrediction();
            p.Ok = false;
            p.Neutral = neutral;
            p.Error = reason ?? "";
            p.ModelVersion = model != null ? (model.ModelVersion ?? "") : "";
            p.ContentClass = "";
            p.Safety = "";
            p.ClassConfidence = 0.0;
            p.SafetyConfidence = 0.0;
            p.CleanScore = 0.0;
            p.BlockProbability = 0.0;
            p.ReviewProbability = 0.0;
            p.SampledBytes = 0;
            return p;
        }

        public static string GetModelVersion(string modelPath)
        {
            LoadedModel m = LoadModel(modelPath);
            return (m.Ok && m.ModelVersion != null) ? m.ModelVersion : "";
        }

        public static ContentPrediction ClassifyFile(string path, string modelPath)
        {
            LoadedModel model = LoadModel(modelPath);
            if (!model.Ok) return NeutralPrediction(model, true, model.Error);
            byte[] sample;
            try { sample = SampleFileBytes(path); }
            catch (Exception ex)
            {
                ContentPrediction p = NeutralPrediction(model, true, "sample-read-error: " + ex.Message);
                return p;
            }
            return PredictWithModel(sample, model);
        }

        public static ContentPrediction ClassifySample(byte[] sample, string modelPath)
        {
            LoadedModel model = LoadModel(modelPath);
            if (!model.Ok) return NeutralPrediction(model, true, model.Error);
            return PredictWithModel(sample, model);
        }

        private static ContentPrediction PredictWithModel(byte[] sample, LoadedModel model)
        {
            if (sample == null) sample = new byte[0];
            byte[] input = new byte[SampleBytes];
            int copyLen = Math.Min(sample.Length, SampleBytes);
            Buffer.BlockCopy(sample, 0, input, 0, copyLen);
            float[] x = new float[SampleBytes];
            for (int i = 0; i < SampleBytes; i++) x[i] = input[i] / 255.0f - 0.5f;
            int C = 1, H = ImageH, W = ImageW;
            Stopwatch sw = Stopwatch.StartNew();
            for (int li = 0; li < 7; li++)
            {
                CnnLayer layer = model.Layers[li];
                x = ConvForward(x, ref C, ref H, ref W, layer);
            }
            // global average pool
            float[] gap = new float[C];
            int plane = H * W;
            for (int c = 0; c < C; c++)
            {
                float sum = 0f;
                int baseIdx = c * plane;
                for (int i = 0; i < plane; i++) sum += x[baseIdx + i];
                gap[c] = sum / plane;
            }
            double[] logitsC = Dense(gap, model.HeadClass);
            double[] logitsS = Dense(gap, model.HeadSafety);
            double[] pc = Softmax(logitsC);
            double[] ps = Softmax(logitsS);
            double[] avg = GeometricMean(pc, ps);
            int classIdx = ArgMax(pc);
            double classConf = pc[classIdx];
            double pclean = avg[0];
            double pblock = avg[2];
            string safety;
            double safetyConf;
            if (pblock >= model.BlockThreshold)
            {
                safety = "block"; safetyConf = pblock;
            }
            else if (pclean >= model.CleanThreshold)
            {
                safety = "clean"; safetyConf = pclean;
            }
            else
            {
                safety = "review";
                safetyConf = 1.0 - Math.Max(pblock, pclean);
                if (safetyConf < 0.0) safetyConf = 0.0;
                if (safetyConf > 1.0) safetyConf = 1.0;
            }
            sw.Stop();

            ContentPrediction p = new ContentPrediction();
            p.Ok = true;
            p.Neutral = false;
            p.Error = "";
            p.ModelVersion = model.ModelVersion ?? "";
            p.ContentClass = ExpectedClassLabels[classIdx];
            p.Safety = safety;
            p.ClassConfidence = Round4(classConf);
            p.SafetyConfidence = Round4(safetyConf);
            p.CleanScore = Round4(pclean);
            p.BlockProbability = Round4(pblock);
            p.ReviewProbability = Round4(avg[1]);
            p.ClassProbs = new double[] { Round6(pc[0]), Round6(pc[1]), Round6(pc[2]) };
            p.SafetyProbs = new double[] { Round6(ps[0]), Round6(ps[1]), Round6(ps[2]) };
            p.AvgProbs = new double[] { Round6(avg[0]), Round6(avg[1]), Round6(avg[2]) };
            p.LatencyMs = sw.Elapsed.TotalMilliseconds;
            p.SampledBytes = SampleBytes;
            return p;
        }

        private static double Round4(double v) { return Math.Round(v, 4, MidpointRounding.AwayFromZero); }
        private static double Round6(double v) { return Math.Round(v, 6, MidpointRounding.AwayFromZero); }

        private static float[] ConvForward(float[] x, ref int C, ref int H, ref int W, CnnLayer l)
        {
            int O = l.Shape[0];
            int Cg = l.Shape[1];
            int kh = l.Shape[2];
            int kw = l.Shape[3];
            int G = l.Groups;
            int Og = O / G;
            if (Cg * G != C) throw new InvalidOperationException("layer channel mismatch: " + l.Name);
            int Hout = (H + 2 * l.Pad - kh) / l.Stride + 1;
            int Wout = (W + 2 * l.Pad - kw) / l.Stride + 1;
            if (Hout <= 0 || Wout <= 0) throw new InvalidOperationException("invalid output size: " + l.Name);
            float[] xp = x;
            int Hp = H, Wp = W;
            if (l.Pad > 0)
            {
                Hp = H + 2 * l.Pad;
                Wp = W + 2 * l.Pad;
                xp = new float[C * Hp * Wp];
                for (int c = 0; c < C; c++)
                {
                    int srcBase = c * H * W;
                    int dstBase = c * Hp * Wp;
                    for (int y = 0; y < H; y++)
                    {
                        int s = srcBase + y * W;
                        int d = dstBase + (y + l.Pad) * Wp + l.Pad;
                        for (int xx = 0; xx < W; xx++) xp[d + xx] = x[s + xx];
                    }
                }
            }
            float[] outArr = new float[O * Hout * Wout];
            int khkw = kh * kw;
            for (int o = 0; o < O; o++)
            {
                int g = o / Og;
                int cbase = g * Cg;
                float bias = l.Bias[o];
                int wBase = o * Cg * khkw;
                for (int oy = 0; oy < Hout; oy++)
                {
                    int iy0 = oy * l.Stride;
                    for (int ox = 0; ox < Wout; ox++)
                    {
                        int ix0 = ox * l.Stride;
                        float sum = bias;
                        for (int cg = 0; cg < Cg; cg++)
                        {
                            int xBase = (cbase + cg) * Hp * Wp;
                            int wcBase = wBase + cg * khkw;
                            for (int i = 0; i < kh; i++)
                            {
                                int xRow = xBase + (iy0 + i) * Wp + ix0;
                                int wRow = wcBase + i * kw;
                                for (int j = 0; j < kw; j++)
                                {
                                    sum += l.W[wRow + j] * xp[xRow + j];
                                }
                            }
                        }
                        if (l.Relu && sum < 0f) sum = 0f;
                        outArr[(o * Hout + oy) * Wout + ox] = sum;
                    }
                }
            }
            C = O; H = Hout; W = Wout;
            return outArr;
        }

        private static double[] Dense(float[] input, CnnLayer l)
        {
            int O = l.Shape[0];
            int D = l.Shape[1];
            double[] z = new double[O];
            for (int o = 0; o < O; o++)
            {
                double s = l.Bias[o];
                int wBase = o * D;
                for (int i = 0; i < D; i++) s += (double)l.W[wBase + i] * input[i];
                z[o] = s;
            }
            return z;
        }

        private static double[] Softmax(double[] z)
        {
            double max = double.NegativeInfinity;
            for (int i = 0; i < z.Length; i++) if (z[i] > max) max = z[i];
            double sum = 0.0;
            double[] e = new double[z.Length];
            for (int i = 0; i < z.Length; i++)
            {
                e[i] = Math.Exp(z[i] - max);
                sum += e[i];
            }
            for (int i = 0; i < z.Length; i++) e[i] /= sum;
            return e;
        }

        private static double[] GeometricMean(double[] a, double[] b)
        {
            double[] g = new double[a.Length];
            double sum = 0.0;
            for (int i = 0; i < a.Length; i++)
            {
                double va = Math.Max(a[i], 1e-9);
                double vb = Math.Max(b[i], 1e-9);
                g[i] = Math.Sqrt(va * vb);
                sum += g[i];
            }
            if (sum <= 0.0) sum = 1.0;
            for (int i = 0; i < g.Length; i++) g[i] /= sum;
            return g;
        }

        private static int ArgMax(double[] a)
        {
            int best = 0;
            for (int i = 1; i < a.Length; i++) if (a[i] > a[best]) best = i;
            return best;
        }
    }

    /// <summary>Minimal recursive JSON parser (objects/arrays/strings/numbers/bools/null).</summary>
    internal static class MiniJson
    {
        public static object Parse(string text)
        {
            if (text == null) throw new FormatException("null json");
            int i = 0;
            object v = ParseValue(text, ref i);
            SkipWs(text, ref i);
            if (i != text.Length) throw new FormatException("trailing json content at " + i);
            return v;
        }

        private static void SkipWs(string s, ref int i)
        {
            while (i < s.Length)
            {
                char c = s[i];
                if (c == ' ' || c == '\t' || c == '\r' || c == '\n') { i++; continue; }
                break;
            }
        }

        private static object ParseValue(string s, ref int i)
        {
            SkipWs(s, ref i);
            if (i >= s.Length) throw new FormatException("unexpected end of json");
            char c = s[i];
            if (c == '{') return ParseObject(s, ref i);
            if (c == '[') return ParseArray(s, ref i);
            if (c == '"') return ParseString(s, ref i);
            if (c == 't') { Expect(s, ref i, "true"); return true; }
            if (c == 'f') { Expect(s, ref i, "false"); return false; }
            if (c == 'n') { Expect(s, ref i, "null"); return null; }
            return ParseNumber(s, ref i);
        }

        private static void Expect(string s, ref int i, string token)
        {
            if (i + token.Length > s.Length || string.CompareOrdinal(s, i, token, 0, token.Length) != 0)
                throw new FormatException("invalid json literal at " + i);
            i += token.Length;
        }

        private static Dictionary<string, object> ParseObject(string s, ref int i)
        {
            Dictionary<string, object> d = new Dictionary<string, object>(StringComparer.Ordinal);
            i++; // {
            SkipWs(s, ref i);
            if (i < s.Length && s[i] == '}') { i++; return d; }
            while (true)
            {
                SkipWs(s, ref i);
                if (i >= s.Length || s[i] != '"') throw new FormatException("expected object key at " + i);
                string key = ParseString(s, ref i);
                SkipWs(s, ref i);
                if (i >= s.Length || s[i] != ':') throw new FormatException("expected ':' at " + i);
                i++;
                d[key] = ParseValue(s, ref i);
                SkipWs(s, ref i);
                if (i >= s.Length) throw new FormatException("unterminated object");
                if (s[i] == ',') { i++; continue; }
                if (s[i] == '}') { i++; return d; }
                throw new FormatException("expected ',' or '}' at " + i);
            }
        }

        private static List<object> ParseArray(string s, ref int i)
        {
            List<object> a = new List<object>();
            i++; // [
            SkipWs(s, ref i);
            if (i < s.Length && s[i] == ']') { i++; return a; }
            while (true)
            {
                a.Add(ParseValue(s, ref i));
                SkipWs(s, ref i);
                if (i >= s.Length) throw new FormatException("unterminated array");
                if (s[i] == ',') { i++; continue; }
                if (s[i] == ']') { i++; return a; }
                throw new FormatException("expected ',' or ']' at " + i);
            }
        }

        private static string ParseString(string s, ref int i)
        {
            StringBuilder sb = new StringBuilder();
            i++; // opening quote
            while (i < s.Length)
            {
                char c = s[i++];
                if (c == '"') return sb.ToString();
                if (c == '\\')
                {
                    if (i >= s.Length) throw new FormatException("bad escape");
                    char e = s[i++];
                    switch (e)
                    {
                        case '"': sb.Append('"'); break;
                        case '\\': sb.Append('\\'); break;
                        case '/': sb.Append('/'); break;
                        case 'b': sb.Append('\b'); break;
                        case 'f': sb.Append('\f'); break;
                        case 'n': sb.Append('\n'); break;
                        case 'r': sb.Append('\r'); break;
                        case 't': sb.Append('\t'); break;
                        case 'u':
                            if (i + 4 > s.Length) throw new FormatException("bad unicode escape");
                            sb.Append((char)int.Parse(s.Substring(i, 4), NumberStyles.HexNumber, CultureInfo.InvariantCulture));
                            i += 4;
                            break;
                        default: throw new FormatException("unknown escape \\" + e);
                    }
                }
                else
                {
                    sb.Append(c);
                }
            }
            throw new FormatException("unterminated string");
        }

        private static object ParseNumber(string s, ref int i)
        {
            int start = i;
            while (i < s.Length)
            {
                char c = s[i];
                if ((c >= '0' && c <= '9') || c == '-' || c == '+' || c == '.' || c == 'e' || c == 'E') i++;
                else break;
            }
            if (i == start) throw new FormatException("invalid json value at " + start);
            double v;
            if (!double.TryParse(s.Substring(start, i - start), NumberStyles.Float, CultureInfo.InvariantCulture, out v))
                throw new FormatException("invalid number at " + start);
            return v;
        }
    }
}
