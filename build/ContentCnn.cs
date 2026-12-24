using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Security.Cryptography;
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
        public double CleanScore;     // min(p_safety(clean), p_coarse(cache_artifact))
        public double BlockProbability;
        public double ReviewProbability;
        public double[] ClassProbs;   // coarse content probabilities (fine head grouped by fineToClass)
        public double[] SafetyProbs;  // calibrated safety probabilities (clean/review/block)
        public double[] AvgProbs;     // legacy alias: same values as ClassProbs
        public double[] FineProbs;    // calibrated fine-content probabilities
        public double LatencyMs;
        public int SampledBytes;
    }

    internal sealed class CnnTensor
    {
        public string Name;
        public int[] Shape;
        public double Scale;
        public double[] W;            // dequantized weights, C-order
        public double[] Bias;
        public byte[] RawWeights;     // raw int8 bytes (for the model hash)
    }

    internal sealed class CnnBlockSpec
    {
        public string Name;
        public int In, Out, Expand, Stride, SeHidden;
        public bool Residual;
        public CnnTensor ExpandW, Dw, Se1, Se2, Project;
    }

    internal sealed class LoadedModel
    {
        public bool Ok;
        public string Error;
        public string ModelVersion;
        public string Architecture;
        public string ModelType;
        public double ThClean, ThBlock, ThUser, ThConf, ThEntropy;
        public double TempSafety, TempFine;
        public string[] ClassLabels;
        public string[] SafetyLabels;
        public string[] FineLabels;
        public int[] FineToClass;
        public CnnTensor Stem;
        public CnnBlockSpec[] Blocks;
        public CnnTensor HeadFine;
        public CnnTensor HeadSafety;
        public int FeatDim;
        public double CnnWeight;
        public string FeatureKind;
        public int FeatureDim;
        public string[] FeatureMagics;
        public string[] FeatureKeywords;
        public byte[][] FeatureKeywordBytes;
        public double[] FeatureMean;
        public double[] FeatureSd;
        public CnnTensor FeatFine;
        public CnnTensor FeatSafety;
        public string FilePath;
        public string ModelHash;
    }

    /// <summary>
    /// Pure C# in-process inference for the KB-level content CNN v2
    /// (config/cache-content-cnn.json, architecture res-se-mbconv-v2).
    /// No network, no external runtime. Missing/corrupt/incompatible/hash-mismatch
    /// models degrade to a neutral prediction and never throw into the scan path.
    /// v1 (ds-conv-v1) model files are rejected as incompatible (neutral).
    /// </summary>
    public static class ContentCnn
    {
        public const int SampleBytes = 4096;
        public const int BlockBytes = 1024;
        public const int ImageW = 64;
        public const int ImageH = 64;
        public const int ModelSchemaVersion = 2;
        public const string ModelArchitecture = "res-se-mbconv-v2";
        public const string ModelTypeName = "kb-res-se-mbconv-cnn";
        public const int FineClassCount = 22;
        private const int StemChannels = 16;
        private const int LastChannels = 48;

        private static readonly string[] ExpectedClassLabels = { "cache_artifact", "unknown", "user_data" };
        private static readonly string[] ExpectedSafetyLabels = { "clean", "review", "block" };
        private static readonly string[] ExpectedFineLabels =
        {
            "cache_chromium_index", "cache_chromium_data", "cache_leveldb", "cache_sqlite",
            "cache_shader", "cache_dump", "cache_package", "cache_font", "cache_text", "cache_other",
            "user_browser_db", "user_chat_db", "user_personal_db", "user_local_storage", "user_config",
            "user_documents", "user_media", "user_save", "user_text",
            "unknown_random", "unknown_binary", "unknown_text"
        };
        private static readonly int[] ExpectedFineToClass =
        {
            0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
            2, 2, 2, 2, 2, 2, 2, 2, 2,
            1, 1, 1
        };
        private static readonly int[][] ExpectedBlockSpecs =
        {
            // in, out, expand, stride, seHidden, residual
            new int[] { 16, 16, 32, 1, 8, 1 },
            new int[] { 16, 32, 64, 2, 16, 0 },
            new int[] { 32, 32, 64, 1, 16, 1 },
            new int[] { 32, 48, 96, 2, 24, 0 },
            new int[] { 48, 48, 96, 1, 24, 1 },
        };
        private static readonly string[] ExpectedBlockNames = { "block1", "block2", "block3", "block4", "block5" };
        // Content-only handcrafted feature magic names (order in the model JSON is hashed and used at inference).
        private static readonly string[] KnownMagicNames =
        {
            "7z", "ar", "chromium_index", "chromium_simple", "dxbc", "dxil", "elf", "gzip", "html", "jpg",
            "json", "leveldb_table", "macho", "mdmp", "mz", "otf", "pdf", "png", "rar", "sqlite",
            "sqlite_wal", "ttf", "v8", "wasm", "woff", "woff2", "xml", "zip"
        };
        // Precomputed byte patterns for content-feature extraction (no per-call allocations).
        private static readonly byte[] Pat7z = { 0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C };
        private static readonly byte[] PatAr = Encoding.ASCII.GetBytes("!<arch>\n");
        private static readonly byte[] PatChromiumIndex = { 0xC3, 0xCA, 0x03, 0xC1 };
        private static readonly byte[] PatChromiumSimple = { 0x30, 0x5C, 0x72, 0xA7, 0x1B, 0x6D, 0xFB, 0xFC };
        private static readonly byte[] PatDxbc = Encoding.ASCII.GetBytes("DXBC");
        private static readonly byte[] PatDxil = Encoding.ASCII.GetBytes("DXIL");
        private static readonly byte[] PatElf = { 0x7F, 0x45, 0x4C, 0x46 };
        private static readonly byte[] PatGzip = { 0x1F, 0x8B };
        private static readonly byte[] PatDoctype = Encoding.ASCII.GetBytes("<!doctype html");
        private static readonly byte[] PatHtml = Encoding.ASCII.GetBytes("<html");
        private static readonly byte[] PatJpg = { 0xFF, 0xD8, 0xFF };
        private static readonly byte[] PatLeveldb = { 0x57, 0xFB, 0x80, 0x8B, 0x24, 0x75, 0x47, 0xDB };
        private static readonly byte[] PatMdmp = Encoding.ASCII.GetBytes("MDMP");
        private static readonly byte[] PatMz = Encoding.ASCII.GetBytes("MZ");
        private static readonly byte[] PatOtf = Encoding.ASCII.GetBytes("OTTO");
        private static readonly byte[] PatPdf = Encoding.ASCII.GetBytes("%PDF-");
        private static readonly byte[] PatPng = { 0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A };
        private static readonly byte[] PatRar = Encoding.ASCII.GetBytes("Rar!");
        private static readonly byte[] PatSqlite = Encoding.ASCII.GetBytes("SQLite format 3\0");
        private static readonly byte[] PatTtf = { 0x00, 0x01, 0x00, 0x00 };
        private static readonly byte[] PatV8CC = Encoding.ASCII.GetBytes("V8CC");
        private static readonly byte[] PatV8Code = Encoding.ASCII.GetBytes("V8 code cache");
        private static readonly byte[] PatWasm = { 0x00, 0x61, 0x73, 0x6D };
        private static readonly byte[] PatWoff = Encoding.ASCII.GetBytes("wOFF");
        private static readonly byte[] PatWoff2 = Encoding.ASCII.GetBytes("wOF2");
        private static readonly byte[] PatZip1 = { 0x50, 0x4B, 0x03, 0x04 };
        private static readonly byte[] PatZip2 = { 0x50, 0x4B, 0x05, 0x06 };
        private static readonly byte[] PatXml = { (byte)'<', (byte)'?', (byte)'x', (byte)'m', (byte)'l' };
        private static readonly string[] ThresholdOrder = { "block", "clean", "conf", "entropy", "user" };
        private static readonly string[] TemperatureOrder = { "fine", "safety" };
        private static readonly object CacheLock = new object();
        private static readonly Dictionary<string, LoadedModel> ModelCache = new Dictionary<string, LoadedModel>();
        private static readonly byte[] HashDomain = Encoding.UTF8.GetBytes("cache-content-cnn/model-hash/v2");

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

        private static string Token(List<object> list, int i)
        {
            if (list == null || i < 0 || i >= list.Count || !(list[i] is string)) return "";
            return (string)list[i];
        }

        private static CnnTensor ParseTensor(object obj, string expectName, int[] expectShape, out string error)
        {
            error = null;
            Dictionary<string, object> d = obj as Dictionary<string, object>;
            if (d == null) { error = "tensor object " + expectName; return null; }
            string name = (d.ContainsKey("name") && d["name"] is string) ? (string)d["name"] : "";
            if (name != expectName) { error = "tensor name " + expectName; return null; }
            List<object> shapeList = d.ContainsKey("shape") ? d["shape"] as List<object> : null;
            if (shapeList == null || shapeList.Count != expectShape.Length) { error = "tensor shape " + expectName; return null; }
            int[] shape = new int[expectShape.Length];
            long count = 1;
            for (int i = 0; i < expectShape.Length; i++)
            {
                shape[i] = ToInt(shapeList[i], -1);
                if (shape[i] != expectShape[i]) { error = "tensor shape " + expectName; return null; }
                count *= shape[i];
                if (count > 4000000) { error = "tensor too large " + expectName; return null; }
            }
            double scale = ToDouble(d.ContainsKey("scale") ? d["scale"] : null, 0.0);
            if (!(scale > 0.0) || double.IsInfinity(scale) || double.IsNaN(scale)) { error = "tensor scale " + expectName; return null; }
            string wB64 = (d.ContainsKey("weights") && d["weights"] is string) ? (string)d["weights"] : "";
            byte[] raw;
            try { raw = Convert.FromBase64String(wB64); } catch { error = "tensor weights " + expectName; return null; }
            if ((long)raw.Length != count) { error = "tensor weight count " + expectName; return null; }
            List<object> biasList = d.ContainsKey("bias") ? d["bias"] as List<object> : null;
            if (biasList == null || biasList.Count != shape[0]) { error = "tensor bias " + expectName; return null; }
            double[] bias = new double[biasList.Count];
            for (int i = 0; i < biasList.Count; i++)
            {
                if (!(biasList[i] is double)) { error = "tensor bias " + expectName; return null; }
                bias[i] = (double)biasList[i];
                if (double.IsNaN(bias[i]) || double.IsInfinity(bias[i])) { error = "tensor bias " + expectName; return null; }
            }
            double[] w = new double[raw.Length];
            for (int i = 0; i < raw.Length; i++) w[i] = (double)((sbyte)raw[i]) * scale;
            CnnTensor t = new CnnTensor();
            t.Name = name;
            t.Shape = shape;
            t.Scale = scale;
            t.W = w;
            t.Bias = bias;
            t.RawWeights = raw;
            return t;
        }

        private static void WriteInt32LE(Stream s, int v)
        {
            s.WriteByte((byte)(v & 0xFF));
            s.WriteByte((byte)((v >> 8) & 0xFF));
            s.WriteByte((byte)((v >> 16) & 0xFF));
            s.WriteByte((byte)((v >> 24) & 0xFF));
        }

        private static void WriteDoubleLE(Stream s, double v)
        {
            byte[] b = BitConverter.GetBytes(v);
            if (!BitConverter.IsLittleEndian) Array.Reverse(b);
            s.Write(b, 0, 8);
        }

        private static void WriteText(Stream s, string text)
        {
            byte[] b = Encoding.UTF8.GetBytes(text);
            s.Write(b, 0, b.Length);
        }

        private static void HashTensor(SHA256 sha, CnnTensor t)
        {
            // Use a MemoryStream for a canonical little-endian byte layout shared with Python.
            using (MemoryStream ms = new MemoryStream())
            {
                WriteText(ms, "tensor:" + t.Name);
                ms.WriteByte(0);
                WriteInt32LE(ms, t.Shape.Length);
                for (int i = 0; i < t.Shape.Length; i++) WriteInt32LE(ms, t.Shape[i]);
                WriteInt32LE(ms, t.RawWeights.Length);
                ms.Write(t.RawWeights, 0, t.RawWeights.Length);
                WriteDoubleLE(ms, t.Scale);
                WriteInt32LE(ms, t.Bias.Length);
                for (int i = 0; i < t.Bias.Length; i++) WriteDoubleLE(ms, t.Bias[i]);
                byte[] buf = ms.ToArray();
                sha.TransformBlock(buf, 0, buf.Length, null, 0);
            }
        }

        private static string ComputeModelHash(LoadedModel m)
        {
            using (SHA256 sha = SHA256.Create())
            {
                using (MemoryStream ms = new MemoryStream())
                {
                    ms.Write(HashDomain, 0, HashDomain.Length);
                    WriteText(ms, m.Architecture); ms.WriteByte(0);
                    WriteText(ms, m.ModelType); ms.WriteByte(0);
                    WriteText(ms, m.ModelVersion); ms.WriteByte(0);
                    WriteText(ms, "class:" + string.Join(",", m.ClassLabels)); ms.WriteByte(0);
                    WriteText(ms, "safety:" + string.Join(",", m.SafetyLabels)); ms.WriteByte(0);
                    WriteText(ms, "fine:" + string.Join(",", m.FineLabels)); ms.WriteByte(0);
                    WriteText(ms, "fineToClass:" + string.Join(",", Array.ConvertAll(m.FineToClass, x => x.ToString(CultureInfo.InvariantCulture)))); ms.WriteByte(0);
                    foreach (string key in ThresholdOrder)
                    {
                        double v = key == "block" ? m.ThBlock : key == "clean" ? m.ThClean : key == "conf" ? m.ThConf : key == "entropy" ? m.ThEntropy : m.ThUser;
                        WriteText(ms, "threshold:" + key); ms.WriteByte(0);
                        WriteDoubleLE(ms, v);
                    }
                    foreach (string key in TemperatureOrder)
                    {
                        double v = key == "fine" ? m.TempFine : m.TempSafety;
                        WriteText(ms, "temperature:" + key); ms.WriteByte(0);
                        WriteDoubleLE(ms, v);
                    }
                    WriteText(ms, "cnnWeight"); ms.WriteByte(0);
                    WriteDoubleLE(ms, m.CnnWeight);
                    WriteText(ms, "features:kind:" + m.FeatureKind); ms.WriteByte(0);
                    WriteInt32LE(ms, m.FeatureDim);
                    WriteText(ms, "features:magics:" + string.Join(",", m.FeatureMagics)); ms.WriteByte(0);
                    WriteText(ms, "features:keywords:" + string.Join(",", m.FeatureKeywords)); ms.WriteByte(0);
                    WriteText(ms, "features:mean"); ms.WriteByte(0);
                    WriteInt32LE(ms, m.FeatureMean.Length);
                    for (int i = 0; i < m.FeatureMean.Length; i++) WriteDoubleLE(ms, m.FeatureMean[i]);
                    WriteText(ms, "features:sd"); ms.WriteByte(0);
                    WriteInt32LE(ms, m.FeatureSd.Length);
                    for (int i = 0; i < m.FeatureSd.Length; i++) WriteDoubleLE(ms, m.FeatureSd[i]);
                    byte[] buf = ms.ToArray();
                    sha.TransformBlock(buf, 0, buf.Length, null, 0);
                }
                HashTensor(sha, m.Stem);
                for (int i = 0; i < m.Blocks.Length; i++)
                {
                    HashTensor(sha, m.Blocks[i].ExpandW);
                    HashTensor(sha, m.Blocks[i].Dw);
                    HashTensor(sha, m.Blocks[i].Se1);
                    HashTensor(sha, m.Blocks[i].Se2);
                    HashTensor(sha, m.Blocks[i].Project);
                }
                HashTensor(sha, m.HeadFine);
                HashTensor(sha, m.HeadSafety);
                HashTensor(sha, m.FeatFine);
                HashTensor(sha, m.FeatSafety);
                sha.TransformFinalBlock(new byte[0], 0, 0);
                byte[] digest = sha.Hash;
                StringBuilder sb = new StringBuilder();
                for (int i = 0; i < digest.Length; i++) sb.Append(digest[i].ToString("x2", CultureInfo.InvariantCulture));
                return sb.ToString();
            }
        }

        private static LoadedModel ParseModel(string text, string fullPath)
        {
            object rootObj = MiniJson.Parse(text);
            Dictionary<string, object> root = rootObj as Dictionary<string, object>;
            if (root == null) return Failure("model-incompatible: root is not an object", "");
            string version = (root.ContainsKey("modelVersion") && root["modelVersion"] is string) ? (string)root["modelVersion"] : "";
            string modelType = (root.ContainsKey("modelType") && root["modelType"] is string) ? (string)root["modelType"] : "";
            string arch = (root.ContainsKey("architecture") && root["architecture"] is string) ? (string)root["architecture"] : "";
            int schema = ToInt(root.ContainsKey("schemaVersion") ? root["schemaVersion"] : null, -1);
            if (schema != ModelSchemaVersion) return Failure("model-incompatible: schemaVersion", version);
            if (arch != ModelArchitecture) return Failure("model-incompatible: architecture", version);
            if (modelType != ModelTypeName) return Failure("model-incompatible: modelType", version);
            if (ToInt(root.ContainsKey("inputBytes") ? root["inputBytes"] : null, -1) != SampleBytes ||
                ToInt(root.ContainsKey("inputHeight") ? root["inputHeight"] : null, -1) != ImageH ||
                ToInt(root.ContainsKey("inputWidth") ? root["inputWidth"] : null, -1) != ImageW)
                return Failure("model-incompatible: input shape", version);
            if (!ToBool(root.ContainsKey("experimental") ? root["experimental"] : null, false) ||
                !ToBool(root.ContainsKey("advisoryOnly") ? root["advisoryOnly"] : null, false))
                return Failure("model-incompatible: advisory flags", version);

            LoadedModel m = new LoadedModel();
            m.Ok = true;
            m.ModelVersion = version;
            m.Architecture = arch;
            m.ModelType = modelType;
            m.FilePath = fullPath;

            // ---- labels ----
            object labelsObj;
            if (!TryGet(root, "labels", out labelsObj)) return Failure("model-incompatible: labels", version);
            Dictionary<string, object> labels = labelsObj as Dictionary<string, object>;
            List<object> clsLabels = (labels != null && labels.ContainsKey("class")) ? labels["class"] as List<object> : null;
            List<object> safLabels = (labels != null && labels.ContainsKey("safety")) ? labels["safety"] as List<object> : null;
            List<object> fineLabels = (labels != null && labels.ContainsKey("fine")) ? labels["fine"] as List<object> : null;
            List<object> fineMap = (labels != null && labels.ContainsKey("fineToClass")) ? labels["fineToClass"] as List<object> : null;
            if (clsLabels == null || safLabels == null || clsLabels.Count != 3 || safLabels.Count != 3)
                return Failure("model-incompatible: label count", version);
            for (int i = 0; i < 3; i++)
            {
                if (!(clsLabels[i] is string) || (string)clsLabels[i] != ExpectedClassLabels[i] ||
                    !(safLabels[i] is string) || (string)safLabels[i] != ExpectedSafetyLabels[i])
                    return Failure("model-incompatible: label order", version);
            }
            if (fineLabels == null || fineLabels.Count != FineClassCount || fineMap == null || fineMap.Count != FineClassCount)
                return Failure("model-incompatible: fine label count", version);
            m.ClassLabels = ExpectedClassLabels;
            m.SafetyLabels = ExpectedSafetyLabels;
            m.FineLabels = new string[FineClassCount];
            m.FineToClass = new int[FineClassCount];
            for (int i = 0; i < FineClassCount; i++)
            {
                if (!(fineLabels[i] is string) || (string)fineLabels[i] != ExpectedFineLabels[i])
                    return Failure("model-incompatible: fine label order", version);
                int c = ToInt(fineMap[i], -1);
                if (c != ExpectedFineToClass[i])
                    return Failure("model-incompatible: fineToClass", version);
                m.FineLabels[i] = (string)fineLabels[i];
                m.FineToClass[i] = c;
            }

            // ---- thresholds / temperatures ----
            object thObj;
            if (!TryGet(root, "thresholds", out thObj)) return Failure("model-incompatible: thresholds", version);
            Dictionary<string, object> th = thObj as Dictionary<string, object>;
            if (th == null) return Failure("model-incompatible: thresholds", version);
            m.ThClean = ToDouble(th.ContainsKey("clean") ? th["clean"] : null, -1.0);
            m.ThBlock = ToDouble(th.ContainsKey("block") ? th["block"] : null, -1.0);
            m.ThUser = ToDouble(th.ContainsKey("user") ? th["user"] : null, -1.0);
            m.ThConf = ToDouble(th.ContainsKey("conf") ? th["conf"] : null, -1.0);
            m.ThEntropy = ToDouble(th.ContainsKey("entropy") ? th["entropy"] : null, -1.0);
            if (!(m.ThClean > 0.0 && m.ThClean < 1.0) || !(m.ThBlock > 0.0 && m.ThBlock < 1.0) ||
                !(m.ThUser > 0.0 && m.ThUser < 1.0) || !(m.ThConf > 0.0 && m.ThConf < 1.0) ||
                !(m.ThEntropy > 0.0 && m.ThEntropy <= 1.0))
                return Failure("model-incompatible: thresholds", version);
            object tempObj;
            if (!TryGet(root, "temperature", out tempObj)) return Failure("model-incompatible: temperature", version);
            Dictionary<string, object> temp = tempObj as Dictionary<string, object>;
            if (temp == null) return Failure("model-incompatible: temperature", version);
            m.TempSafety = ToDouble(temp.ContainsKey("safety") ? temp["safety"] : null, -1.0);
            m.TempFine = ToDouble(temp.ContainsKey("fine") ? temp["fine"] : null, -1.0);
            if (!(m.TempSafety > 0.0 && m.TempSafety < 10.0) || !(m.TempFine > 0.0 && m.TempFine < 10.0) ||
                double.IsNaN(m.TempSafety) || double.IsNaN(m.TempFine))
                return Failure("model-incompatible: temperature", version);

            // ---- tensors ----
            string err;
            object stemObj;
            if (!TryGet(root, "stem", out stemObj)) return Failure("model-incompatible: stem", version);
            m.Stem = ParseTensor(stemObj, "stem", new int[] { StemChannels, 1, 3, 3 }, out err);
            if (m.Stem == null) return Failure("model-incompatible: " + err, version);
            Dictionary<string, object> stemDict = stemObj as Dictionary<string, object>;
            if (ToInt(stemDict.ContainsKey("stride") ? stemDict["stride"] : null, -1) != 2 ||
                ToInt(stemDict.ContainsKey("pad") ? stemDict["pad"] : null, -1) != 1 ||
                !ToBool(stemDict.ContainsKey("relu") ? stemDict["relu"] : null, false))
                return Failure("model-incompatible: stem op", version);

            object blocksObj;
            if (!TryGet(root, "blocks", out blocksObj)) return Failure("model-incompatible: blocks", version);
            List<object> blocksList = blocksObj as List<object>;
            if (blocksList == null || blocksList.Count != ExpectedBlockSpecs.Length)
                return Failure("model-incompatible: block count", version);
            m.Blocks = new CnnBlockSpec[blocksList.Count];
            for (int bi = 0; bi < blocksList.Count; bi++)
            {
                Dictionary<string, object> bd = blocksList[bi] as Dictionary<string, object>;
                if (bd == null) return Failure("model-incompatible: block object", version);
                string name = (bd.ContainsKey("name") && bd["name"] is string) ? (string)bd["name"] : "";
                int[] exp = ExpectedBlockSpecs[bi];
                if (name != ExpectedBlockNames[bi]) return Failure("model-incompatible: block name " + bi, version);
                if (ToInt(bd.ContainsKey("in") ? bd["in"] : null, -1) != exp[0] ||
                    ToInt(bd.ContainsKey("out") ? bd["out"] : null, -1) != exp[1] ||
                    ToInt(bd.ContainsKey("expandChannels") ? bd["expandChannels"] : null, -1) != exp[2] ||
                    ToInt(bd.ContainsKey("stride") ? bd["stride"] : null, -1) != exp[3] ||
                    ToInt(bd.ContainsKey("seHidden") ? bd["seHidden"] : null, -1) != exp[4] ||
                    ToInt(bd.ContainsKey("kernel") ? bd["kernel"] : null, -1) != 3 ||
                    ToBool(bd.ContainsKey("residual") ? bd["residual"] : null, !(exp[5] == 1)) != (exp[5] == 1))
                    return Failure("model-incompatible: block spec " + name, version);
                CnnBlockSpec b = new CnnBlockSpec();
                b.Name = name; b.In = exp[0]; b.Out = exp[1]; b.Expand = exp[2]; b.Stride = exp[3];
                b.SeHidden = exp[4]; b.Residual = exp[5] == 1;
                object sub;
                if (!TryGet(bd, "expand", out sub)) return Failure("model-incompatible: block expand " + name, version);
                b.ExpandW = ParseTensor(sub, name + ".expand", new int[] { b.Expand, b.In, 1, 1 }, out err);
                if (b.ExpandW == null) return Failure("model-incompatible: " + err, version);
                if (ToInt((sub as Dictionary<string, object>).ContainsKey("pad") ? ((Dictionary<string, object>)sub)["pad"] : null, -1) != 0)
                    return Failure("model-incompatible: block expand pad " + name, version);
                if (!TryGet(bd, "dw", out sub)) return Failure("model-incompatible: block dw " + name, version);
                b.Dw = ParseTensor(sub, name + ".dw", new int[] { b.Expand, 1, 3, 3 }, out err);
                if (b.Dw == null) return Failure("model-incompatible: " + err, version);
                if (ToInt((sub as Dictionary<string, object>).ContainsKey("pad") ? ((Dictionary<string, object>)sub)["pad"] : null, -1) != 1)
                    return Failure("model-incompatible: block dw pad " + name, version);
                if (!TryGet(bd, "se1", out sub)) return Failure("model-incompatible: block se1 " + name, version);
                b.Se1 = ParseTensor(sub, name + ".se1", new int[] { b.SeHidden, b.Expand }, out err);
                if (b.Se1 == null) return Failure("model-incompatible: " + err, version);
                if (!TryGet(bd, "se2", out sub)) return Failure("model-incompatible: block se2 " + name, version);
                b.Se2 = ParseTensor(sub, name + ".se2", new int[] { b.Expand, b.SeHidden }, out err);
                if (b.Se2 == null) return Failure("model-incompatible: " + err, version);
                if (!TryGet(bd, "project", out sub)) return Failure("model-incompatible: block project " + name, version);
                b.Project = ParseTensor(sub, name + ".project", new int[] { b.Out, b.Expand, 1, 1 }, out err);
                if (b.Project == null) return Failure("model-incompatible: " + err, version);
                if (ToInt((sub as Dictionary<string, object>).ContainsKey("pad") ? ((Dictionary<string, object>)sub)["pad"] : null, -1) != 0)
                    return Failure("model-incompatible: block project pad " + name, version);
                m.Blocks[bi] = b;
            }
            m.FeatDim = 2 * LastChannels;
            object headsObj;
            if (!TryGet(root, "heads", out headsObj)) return Failure("model-incompatible: heads", version);
            Dictionary<string, object> heads = headsObj as Dictionary<string, object>;
            if (heads == null) return Failure("model-incompatible: heads", version);
            object headObj;
            if (!TryGet(heads, "fine", out headObj)) return Failure("model-incompatible: head fine", version);
            m.HeadFine = ParseTensor(headObj, "head_fine", new int[] { FineClassCount, m.FeatDim }, out err);
            if (m.HeadFine == null) return Failure("model-incompatible: " + err, version);
            if (!TryGet(heads, "safety", out headObj)) return Failure("model-incompatible: head safety", version);
            m.HeadSafety = ParseTensor(headObj, "head_safety", new int[] { 3, m.FeatDim }, out err);
            if (m.HeadSafety == null) return Failure("model-incompatible: " + err, version);

            // ---- content-feature branch (content-only handcrafted 4KB-byte statistics) ----
            m.CnnWeight = ToDouble(root.ContainsKey("cnnWeight") ? root["cnnWeight"] : null, -1.0);
            if (double.IsNaN(m.CnnWeight) || double.IsInfinity(m.CnnWeight) || m.CnnWeight < 0.0 || m.CnnWeight > 2.0)
                return Failure("model-incompatible: cnnWeight", version);
            object cfObj;
            if (!TryGet(root, "contentFeatures", out cfObj)) return Failure("model-incompatible: contentFeatures", version);
            Dictionary<string, object> cf = cfObj as Dictionary<string, object>;
            if (cf == null) return Failure("model-incompatible: contentFeatures", version);
            string fk = (cf.ContainsKey("kind") && cf["kind"] is string) ? (string)cf["kind"] : "";
            if (fk != "handcrafted-content-v1") return Failure("model-incompatible: feature kind", version);
            int fdim = ToInt(cf.ContainsKey("dim") ? cf["dim"] : null, -1);
            List<object> magicsList = cf.ContainsKey("magics") ? cf["magics"] as List<object> : null;
            List<object> kwList = cf.ContainsKey("keywords") ? cf["keywords"] as List<object> : null;
            List<object> meanList = cf.ContainsKey("mean") ? cf["mean"] as List<object> : null;
            List<object> sdList = cf.ContainsKey("sd") ? cf["sd"] as List<object> : null;
            if (magicsList == null || kwList == null || meanList == null || sdList == null)
                return Failure("model-incompatible: feature lists", version);
            if (magicsList.Count != KnownMagicNames.Length || kwList.Count < 1 || kwList.Count > 256)
                return Failure("model-incompatible: feature list size", version);
            if (fdim != 9 + magicsList.Count + kwList.Count + 16 || fdim > 512)
                return Failure("model-incompatible: feature dim", version);
            m.FeatureKind = fk;
            m.FeatureDim = fdim;
            m.FeatureMagics = new string[magicsList.Count];
            bool[] seenMagic = new bool[KnownMagicNames.Length];
            for (int i = 0; i < magicsList.Count; i++)
            {
                string s = magicsList[i] as string;
                int ki = s == null ? -1 : Array.IndexOf(KnownMagicNames, s);
                if (ki < 0 || seenMagic[ki]) return Failure("model-incompatible: feature magic name", version);
                seenMagic[ki] = true;
                m.FeatureMagics[i] = s;
            }
            m.FeatureKeywords = new string[kwList.Count];
            for (int i = 0; i < kwList.Count; i++)
            {
                string s = kwList[i] as string;
                if (s == null || s.Length < 1 || s.Length > 64 || s.IndexOf(',') >= 0)
                    return Failure("model-incompatible: feature keyword", version);
                for (int j = 0; j < s.Length; j++) { if (s[j] < 0x20 || s[j] > 0x7e) return Failure("model-incompatible: feature keyword", version); }
                m.FeatureKeywords[i] = s;
            }
            m.FeatureKeywordBytes = new byte[m.FeatureKeywords.Length][];
            for (int i = 0; i < m.FeatureKeywords.Length; i++) m.FeatureKeywordBytes[i] = LowerAscii(Encoding.ASCII.GetBytes(m.FeatureKeywords[i]));
            if (meanList.Count != fdim || sdList.Count != fdim)
                return Failure("model-incompatible: feature norm length", version);
            m.FeatureMean = new double[fdim];
            m.FeatureSd = new double[fdim];
            for (int i = 0; i < fdim; i++)
            {
                if (!(meanList[i] is double) || !(sdList[i] is double))
                    return Failure("model-incompatible: feature norm type", version);
                double mv = (double)meanList[i];
                double sv = (double)sdList[i];
                if (double.IsNaN(mv) || double.IsInfinity(mv) || double.IsNaN(sv) || double.IsInfinity(sv) || !(sv > 0.0))
                    return Failure("model-incompatible: feature norm value", version);
                m.FeatureMean[i] = mv;
                m.FeatureSd[i] = sv;
            }
            object fobj;
            if (!TryGet(cf, "fine", out fobj)) return Failure("model-incompatible: feature fine head", version);
            m.FeatFine = ParseTensor(fobj, "feat_fine", new int[] { FineClassCount, fdim }, out err);
            if (m.FeatFine == null) return Failure("model-incompatible: " + err, version);
            if (!TryGet(cf, "safety", out fobj)) return Failure("model-incompatible: feature safety head", version);
            m.FeatSafety = ParseTensor(fobj, "feat_safety", new int[] { 3, fdim }, out err);
            if (m.FeatSafety == null) return Failure("model-incompatible: " + err, version);

            // ---- model hash ----
            string declared = (root.ContainsKey("modelHash") && root["modelHash"] is string) ? (string)root["modelHash"] : "";
            if (declared.Length != 64) return Failure("model-hash-mismatch", version);
            m.ModelHash = ComputeModelHash(m);
            if (!string.Equals(m.ModelHash, declared, StringComparison.OrdinalIgnoreCase))
                return Failure("model-hash-mismatch", version);
            m.Ok = true;
            return m;
        }

        // ------------------------------------------------------------------
        // Inference
        // ------------------------------------------------------------------
        // Per-thread scratch pool for large inference intermediates (avoids LOH churn/GC spikes).
        [ThreadStatic] private static List<double[]> _borrowed;
        [ThreadStatic] private static Dictionary<int, Stack<double[]>> _pool;

        private static double[] Alloc(int n)
        {
            if (_pool == null) _pool = new Dictionary<int, Stack<double[]>>();
            if (_borrowed == null) _borrowed = new List<double[]>();
            Stack<double[]> st;
            double[] a = null;
            if (_pool.TryGetValue(n, out st) && st.Count > 0) a = st.Pop();
            if (a == null) a = new double[n];
            else Array.Clear(a, 0, n);
            _borrowed.Add(a);
            return a;
        }

        private static void ReleaseBorrowed()
        {
            if (_borrowed == null || _pool == null) return;
            for (int i = 0; i < _borrowed.Count; i++)
            {
                double[] a = _borrowed[i];
                Stack<double[]> st;
                if (!_pool.TryGetValue(a.Length, out st)) { st = new Stack<double[]>(); _pool[a.Length] = st; }
                st.Push(a);
            }
            _borrowed.Clear();
        }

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
            catch (Exception ex) { return NeutralPrediction(model, true, "sample-read-error: " + ex.Message); }
            try { return PredictWithModel(sample, model); }
            catch (Exception ex) { return NeutralPrediction(model, true, "inference-error: " + ex.Message); }
        }

        public static ContentPrediction ClassifySample(byte[] sample, string modelPath)
        {
            LoadedModel model = LoadModel(modelPath);
            if (!model.Ok) return NeutralPrediction(model, true, model.Error);
            try { return PredictWithModel(sample, model); }
            catch (Exception ex) { return NeutralPrediction(model, true, "inference-error: " + ex.Message); }
        }

        // ------------------------------------------------------------------
        // Content-only handcrafted features (must match ml/content_common.py baseline_features).
        // Uses only the 4096-byte content sample: no path, filename or other metadata.
        // ------------------------------------------------------------------
        private static bool IsAsciiWs(byte b) { return b == 32 || (b >= 9 && b <= 13); }

        private static byte[] LowerAscii(byte[] s)
        {
            byte[] r = new byte[s.Length];
            for (int i = 0; i < s.Length; i++)
            {
                byte b = s[i];
                r[i] = (b >= 65 && b <= 90) ? (byte)(b + 32) : b;
            }
            return r;
        }

        private static int IndexOfBytes(byte[] s, byte[] pat, int start, int end)
        {
            if (pat.Length == 0 || end > s.Length) return -1;
            if (start < 0) start = 0;
            int last = end - pat.Length;
            for (int i = start; i <= last; i++)
            {
                int j = 0;
                while (j < pat.Length && s[i + j] == pat[j]) j++;
                if (j == pat.Length) return i;
            }
            return -1;
        }

        private static bool StartsWithBytes(byte[] s, params byte[][] pats)
        {
            for (int p = 0; p < pats.Length; p++)
            {
                byte[] pat = pats[p];
                if (pat.Length > s.Length) continue;
                bool ok = true;
                for (int i = 0; i < pat.Length; i++) { if (s[i] != pat[i]) { ok = false; break; } }
                if (ok) return true;
            }
            return false;
        }


        private static bool CheckMagic(string name, byte[] input, byte[] low, double printable)
        {
            int n = input.Length;
            switch (name)
            {
                case "7z": return StartsWithBytes(input, Pat7z);
                case "ar": return StartsWithBytes(input, PatAr);
                case "chromium_index": return StartsWithBytes(input, PatChromiumIndex);
                case "chromium_simple": return StartsWithBytes(input, PatChromiumSimple);
                case "dxbc": return IndexOfBytes(input, PatDxbc, 0, Math.Min(64, n)) >= 0;
                case "dxil": return IndexOfBytes(input, PatDxil, 0, Math.Min(128, n)) >= 0;
                case "elf": return StartsWithBytes(input, PatElf);
                case "gzip": return StartsWithBytes(input, PatGzip);
                case "html":
                    return IndexOfBytes(low, PatDoctype, 0, Math.Min(256, n)) >= 0 ||
                           IndexOfBytes(low, PatHtml, 0, Math.Min(256, n)) >= 0;
                case "jpg": return StartsWithBytes(input, PatJpg);
                case "json":
                    {
                        int f = 0;
                        while (f < n && IsAsciiWs(input[f])) f++;
                        return f < n && (input[f] == (byte)'{' || input[f] == (byte)'[') && printable > 0.85;
                    }
                case "leveldb_table":
                    return IndexOfBytes(input, PatLeveldb, Math.Max(0, n - 64), n) >= 0;
                case "macho":
                    if (n < 4) return false;
                    return (input[0] == 0xCF && input[1] == 0xFA && input[2] == 0xED && input[3] == 0xFE) ||
                           (input[0] == 0xCE && input[1] == 0xFA && input[2] == 0xED && input[3] == 0xFE) ||
                           (input[0] == 0xFE && input[1] == 0xED && input[2] == 0xFA && input[3] == 0xCF) ||
                           (input[0] == 0xFE && input[1] == 0xED && input[2] == 0xFA && input[3] == 0xCE);
                case "mdmp": return StartsWithBytes(input, PatMdmp);
                case "mz": return StartsWithBytes(input, PatMz);
                case "otf": return StartsWithBytes(input, PatOtf);
                case "pdf": return StartsWithBytes(input, PatPdf);
                case "png": return StartsWithBytes(input, PatPng);
                case "rar": return StartsWithBytes(input, PatRar);
                case "sqlite": return StartsWithBytes(input, PatSqlite);
                case "sqlite_wal":
                    if (n < 4) return false;
                    return input[0] == 0x37 && input[1] == 0x7F && input[2] == 0x06 && (input[3] == 0x82 || input[3] == 0x83);
                case "ttf": return StartsWithBytes(input, PatTtf);
                case "v8":
                    return StartsWithBytes(input, PatV8CC) || IndexOfBytes(input, PatV8Code, 0, Math.Min(256, n)) >= 0;
                case "wasm": return StartsWithBytes(input, PatWasm);
                case "woff": return StartsWithBytes(input, PatWoff);
                case "woff2": return StartsWithBytes(input, PatWoff2);
                case "xml":
                    {
                        int x = 0;
                        while (x < n && IsAsciiWs(input[x])) x++;
                        if (x + 5 > n) return false;
                        for (int i = 0; i < 5; i++)
                        {
                            byte b = input[x + i];
                            if (b >= 65 && b <= 90) b = (byte)(b + 32);
                            if (b != PatXml[i]) return false;
                        }
                        return true;
                    }
                case "zip":
                    return StartsWithBytes(input, PatZip1, PatZip2);
                default: return false;
            }
        }

        private static double[] ContentFeatureVector(byte[] input, LoadedModel model)
        {
            int n = input.Length;
            double nD = n == 0 ? 1.0 : (double)n;
            int[] counts = new int[256];
            double printableCount = 0.0, nul = 0.0, high = 0.0, alpha = 0.0, digit = 0.0, spaces = 0.0, newline = 0.0;
            for (int i = 0; i < n; i++)
            {
                byte b = input[i];
                counts[b]++;
                if ((b >= 32 && b <= 126) || b == 9 || b == 10 || b == 13) printableCount++;
                if (b == 0) nul++;
                if (b >= 128) high++;
                if ((b >= 65 && b <= 90) || (b >= 97 && b <= 122)) alpha++;
                if (b >= 48 && b <= 57) digit++;
                if (b == 32) spaces++;
                if (b == 10) newline++;
            }
            double h = 0.0;
            double log2 = Math.Log(2.0);
            for (int i = 0; i < 256; i++)
            {
                if (counts[i] > 0)
                {
                    double p = counts[i] / nD;
                    h -= p * (Math.Log(p) / log2);
                }
            }
            double entropy = h / 8.0;
            double printable = printableCount / nD;
            byte[] low = LowerAscii(input);
            double[] f = new double[model.FeatureDim];
            f[0] = entropy;
            f[1] = printable;
            f[2] = nul / nD;
            f[3] = high / nD;
            f[4] = alpha / nD;
            f[5] = digit / nD;
            f[6] = spaces / nD;
            f[7] = newline / nD;
            f[8] = (double)n;
            int idx = 9;
            for (int i = 0; i < model.FeatureMagics.Length; i++) f[idx++] = CheckMagic(model.FeatureMagics[i], input, low, printable) ? 1.0 : 0.0;
            byte[][] kws = model.FeatureKeywordBytes;
            for (int i = 0; i < kws.Length; i++)
            {
                f[idx++] = IndexOfBytes(low, kws[i], 0, low.Length) >= 0 ? 1.0 : 0.0;
            }
            int[] hist = new int[16];
            for (int i = 0; i < n; i++) hist[input[i] >> 4]++;
            for (int i = 0; i < 16; i++) f[idx++] = hist[i] / nD;
            for (int i = 0; i < model.FeatureDim; i++) f[i] = (f[i] - model.FeatureMean[i]) / model.FeatureSd[i];
            return f;
        }

        private static ContentPrediction PredictWithModel(byte[] sample, LoadedModel model)
        {
            if (sample == null) sample = new byte[0];
            byte[] input = new byte[SampleBytes];
            int copyLen = Math.Min(sample.Length, SampleBytes);
            Buffer.BlockCopy(sample, 0, input, 0, copyLen);
            double[] x = Alloc(SampleBytes);
            for (int i = 0; i < SampleBytes; i++) x[i] = input[i] / 255.0 - 0.5;
            int C = 1, H = ImageH, W = ImageW;
            Stopwatch sw = Stopwatch.StartNew();

            try
            {
                // stem: Conv 3x3 s2 pad 1 (BN folded) + ReLU
                x = Conv3x3Seq(x, ref C, ref H, ref W, model.Stem, 2, 1, true);
                for (int bi = 0; bi < model.Blocks.Length; bi++)
                {
                    CnnBlockSpec b = model.Blocks[bi];
                    int E = b.Expand;
                    double[] e = Conv1x1(x, C, H, W, b.ExpandW, true);
                    double[] d = Dw3x3(e, E, H, W, b.Dw, b.Stride, 1, true);
                    int Ho = (H + 2 - 3) / b.Stride + 1;
                    int Wo = (W + 2 - 3) / b.Stride + 1;
                    double[] s = SqueezeExcite(d, E, Ho, Wo, b.Se1, b.Se2);
                    double[] proj = Conv1x1(s, E, Ho, Wo, b.Project, false);
                    if (b.Residual)
                    {
                        for (int i = 0; i < proj.Length; i++) proj[i] += x[i];
                    }
                    x = proj; C = b.Out; H = Ho; W = Wo;
                }
                // head features: concat(global average pool, global max pool)
                int plane = H * W;
                double[] feat = Alloc(model.FeatDim);
                for (int c = 0; c < C; c++)
                {
                    int baseIdx = c * plane;
                    double sum = 0.0;
                    double max = double.NegativeInfinity;
                    for (int i = 0; i < plane; i++)
                    {
                        double v = x[baseIdx + i];
                        sum += v;
                        if (v > max) max = v;
                    }
                    feat[c] = sum / plane;
                    feat[C + c] = max;
                }
                double[] cnnFine = Dense(feat, model.HeadFine, model.FineLabels.Length);
                double[] cnnSafe = Dense(feat, model.HeadSafety, 3);
                double[] contentFeat = ContentFeatureVector(input, model);
                double[] featFine = Dense(contentFeat, model.FeatFine, model.FineLabels.Length);
                double[] featSafe = Dense(contentFeat, model.FeatSafety, 3);
                double[] logitsFine = new double[cnnFine.Length];
                double[] logitsSafe = new double[3];
                for (int i = 0; i < logitsFine.Length; i++) logitsFine[i] = featFine[i] + model.CnnWeight * cnnFine[i];
                for (int i = 0; i < 3; i++) logitsSafe[i] = featSafe[i] + model.CnnWeight * cnnSafe[i];
                double[] pf = Softmax(logitsFine, model.TempFine);
                double[] ps = Softmax(logitsSafe, model.TempSafety);
                double[] pc = new double[3];
                for (int i = 0; i < pf.Length; i++) pc[model.FineToClass[i]] += pf[i];
                double pclean = ps[0];
                double pblock = ps[2];
                double puser = pc[2];
                double pcache = pc[0];
                double confS = Math.Max(ps[0], Math.Max(ps[1], ps[2]));
                double entropy = 0.0;
                for (int i = 0; i < 3; i++)
                {
                    if (ps[i] > 1e-300) entropy -= ps[i] * Math.Log(ps[i]);
                }
                entropy /= Math.Log(3.0);
                if (entropy < 0.0) entropy = 0.0;
                if (entropy > 1.0) entropy = 1.0;
                bool isBlock = pblock >= model.ThBlock || puser >= model.ThUser;
                bool canClean = !isBlock && pclean >= model.ThClean && pcache >= model.ThClean &&
                                confS >= model.ThConf && entropy <= model.ThEntropy;
                string safety;
                double safetyConf;
                double cleanScore = Math.Min(pclean, pcache);
                if (isBlock)
                {
                    safety = "block"; safetyConf = pblock;
                }
                else if (canClean)
                {
                    safety = "clean"; safetyConf = cleanScore;
                }
                else
                {
                    safety = "review";
                    safetyConf = 1.0 - Math.Max(pblock, pclean);
                    if (safetyConf < 0.0) safetyConf = 0.0;
                    if (safetyConf > 1.0) safetyConf = 1.0;
                }
                int classIdx = 0;
                for (int i = 1; i < 3; i++) if (pc[i] > pc[classIdx]) classIdx = i;
                sw.Stop();

                ContentPrediction p = new ContentPrediction();
                p.Ok = true;
                p.Neutral = false;
                p.Error = "";
                p.ModelVersion = model.ModelVersion ?? "";
                p.ContentClass = ExpectedClassLabels[classIdx];
                p.Safety = safety;
                p.ClassConfidence = Round4(pc[classIdx]);
                p.SafetyConfidence = Round4(safetyConf);
                p.CleanScore = Round4(cleanScore);
                p.BlockProbability = Round4(pblock);
                p.ReviewProbability = Round4(ps[1]);
                p.ClassProbs = new double[] { Round6(pc[0]), Round6(pc[1]), Round6(pc[2]) };
                p.SafetyProbs = new double[] { Round6(ps[0]), Round6(ps[1]), Round6(ps[2]) };
                p.AvgProbs = new double[] { p.ClassProbs[0], p.ClassProbs[1], p.ClassProbs[2] };
                p.FineProbs = new double[pf.Length];
                for (int i = 0; i < pf.Length; i++) p.FineProbs[i] = Round6(pf[i]);
                p.LatencyMs = sw.Elapsed.TotalMilliseconds;
                p.SampledBytes = SampleBytes;
                return p;
            }
            finally
            {
                ReleaseBorrowed();
            }
        }

        private static double Round4(double v) { return Math.Round(v, 4, MidpointRounding.AwayFromZero); }
        private static double Round6(double v) { return Math.Round(v, 6, MidpointRounding.AwayFromZero); }

        private static double[] Pad1(double[] x, int C, int H, int W, out int Hp, out int Wp)
        {
            Hp = H + 2; Wp = W + 2;
            double[] xp = Alloc(C * Hp * Wp);
            for (int c = 0; c < C; c++)
            {
                int src = c * H * W;
                int dst = c * Hp * Wp;
                for (int y = 0; y < H; y++)
                {
                    int s = src + y * W;
                    int d = dst + (y + 1) * Wp + 1;
                    for (int xx = 0; xx < W; xx++) xp[d + xx] = x[s + xx];
                }
            }
            return xp;
        }

        // Standard 3x3 convolution (groups=1, input channels may be >1), stride/pad, folded BN bias.
        private static double[] Conv3x3Seq(double[] x, ref int C, ref int H, ref int W, CnnTensor t, int stride, int pad, bool relu)
        {
            int O = t.Shape[0];
            int Cin = t.Shape[1];
            if (Cin * 1 != C) throw new InvalidOperationException("stem channel mismatch");
            int Hp, Wp;
            double[] xp = Pad1(x, C, H, W, out Hp, out Wp);
            int Hout = (H + 2 - 3) / stride + 1;
            int Wout = (W + 2 - 3) / stride + 1;
            double[] y = Alloc(O * Hout * Wout);
            int plane = Hout * Wout;
            for (int o = 0; o < O; o++)
            {
                int wBase = o * Cin * 9;
                double bias = t.Bias[o];
                int yBase = o * plane;
                for (int oy = 0; oy < Hout; oy++)
                {
                    int iy = oy * stride;
                    for (int ox = 0; ox < Wout; ox++)
                    {
                        int ix = ox * stride;
                        double sum = bias;
                        for (int c = 0; c < Cin; c++)
                        {
                            int xBase = c * Hp * Wp + iy * Wp + ix;
                            int wc = wBase + c * 9;
                            sum += t.W[wc] * xp[xBase] + t.W[wc + 1] * xp[xBase + 1] + t.W[wc + 2] * xp[xBase + 2]
                                 + t.W[wc + 3] * xp[xBase + Wp] + t.W[wc + 4] * xp[xBase + Wp + 1] + t.W[wc + 5] * xp[xBase + Wp + 2]
                                 + t.W[wc + 6] * xp[xBase + 2 * Wp] + t.W[wc + 7] * xp[xBase + 2 * Wp + 1] + t.W[wc + 8] * xp[xBase + 2 * Wp + 2];
                        }
                        y[yBase + oy * Wout + ox] = relu && sum < 0.0 ? 0.0 : sum;
                    }
                }
            }
            C = O; H = Hout; W = Wout;
            return y;
        }

        // 1x1 convolution, optional ReLU (applied after the folded BN bias).
        private static double[] Conv1x1(double[] x, int C, int H, int W, CnnTensor t, bool relu)
        {
            int O = t.Shape[0];
            if (t.Shape[1] != C || t.Shape[2] != 1 || t.Shape[3] != 1) throw new InvalidOperationException("1x1 shape mismatch");
            int plane = H * W;
            double[] y = Alloc(O * plane);
            for (int o = 0; o < O; o++)
            {
                int yBase = o * plane;
                for (int i = 0; i < plane; i++) y[yBase + i] = 0.0;
                int wBase = o * C;
                for (int c = 0; c < C; c++)
                {
                    double w = t.W[wBase + c];
                    int xBase = c * plane;
                    for (int i = 0; i < plane; i++) y[yBase + i] += w * x[xBase + i];
                }
                double bias = t.Bias[o];
                if (relu)
                {
                    for (int i = 0; i < plane; i++) { double v = y[yBase + i] + bias; y[yBase + i] = v > 0.0 ? v : 0.0; }
                }
                else
                {
                    for (int i = 0; i < plane; i++) y[yBase + i] += bias;
                }
            }
            return y;
        }

        // Depthwise 3x3 convolution, stride 1 or 2, pad 1, optional ReLU.
        private static double[] Dw3x3(double[] x, int C, int H, int W, CnnTensor t, int stride, int pad, bool relu)
        {
            if (t.Shape[0] != C || t.Shape[1] != 1 || t.Shape[2] != 3 || t.Shape[3] != 3) throw new InvalidOperationException("dw shape mismatch");
            int Hp, Wp;
            double[] xp = Pad1(x, C, H, W, out Hp, out Wp);
            int Hout = (H + 2 - 3) / stride + 1;
            int Wout = (W + 2 - 3) / stride + 1;
            double[] y = Alloc(C * Hout * Wout);
            int plane = Hout * Wout;
            for (int c = 0; c < C; c++)
            {
                int wBase = c * 9;
                double w0 = t.W[wBase], w1 = t.W[wBase + 1], w2 = t.W[wBase + 2];
                double w3 = t.W[wBase + 3], w4 = t.W[wBase + 4], w5 = t.W[wBase + 5];
                double w6 = t.W[wBase + 6], w7 = t.W[wBase + 7], w8 = t.W[wBase + 8];
                double bias = t.Bias[c];
                int yBase = c * plane;
                int xBase = c * Hp * Wp;
                for (int oy = 0; oy < Hout; oy++)
                {
                    int iy = oy * stride;
                    for (int ox = 0; ox < Wout; ox++)
                    {
                        int ix = ox * stride;
                        int b = xBase + iy * Wp + ix;
                        double sum = bias + w0 * xp[b] + w1 * xp[b + 1] + w2 * xp[b + 2]
                                     + w3 * xp[b + Wp] + w4 * xp[b + Wp + 1] + w5 * xp[b + Wp + 2]
                                     + w6 * xp[b + 2 * Wp] + w7 * xp[b + 2 * Wp + 1] + w8 * xp[b + 2 * Wp + 2];
                        y[yBase + oy * Wout + ox] = relu && sum < 0.0 ? 0.0 : sum;
                    }
                }
            }
            return y;
        }

        private static double[] SqueezeExcite(double[] x, int C, int H, int W, CnnTensor se1, CnnTensor se2)
        {
            int hidden = se1.Shape[0];
            int plane = H * W;
            double[] s = new double[C];
            for (int c = 0; c < C; c++)
            {
                int baseIdx = c * plane;
                double sum = 0.0;
                for (int i = 0; i < plane; i++) sum += x[baseIdx + i];
                s[c] = sum / plane;
            }
            double[] h = new double[hidden];
            for (int j = 0; j < hidden; j++)
            {
                double sum = se1.Bias[j];
                int wBase = j * C;
                for (int c = 0; c < C; c++) sum += se1.W[wBase + c] * s[c];
                h[j] = sum > 0.0 ? sum : 0.0;
            }
            double[] g = new double[C];
            for (int c = 0; c < C; c++)
            {
                double sum = se2.Bias[c];
                int wBase = c * hidden;
                for (int j = 0; j < hidden; j++) sum += se2.W[wBase + j] * h[j];
                g[c] = 1.0 / (1.0 + Math.Exp(-sum));
            }
            double[] y = Alloc(x.Length);
            for (int c = 0; c < C; c++)
            {
                double gc = g[c];
                int baseIdx = c * plane;
                for (int i = 0; i < plane; i++) y[baseIdx + i] = x[baseIdx + i] * gc;
            }
            return y;
        }

        private static double[] Dense(double[] input, CnnTensor t, int O)
        {
            int D = t.Shape[1];
            if (input.Length != D) throw new InvalidOperationException("linear shape mismatch");
            double[] z = new double[O];
            for (int o = 0; o < O; o++)
            {
                double s = t.Bias[o];
                int wBase = o * D;
                for (int i = 0; i < D; i++) s += t.W[wBase + i] * input[i];
                z[o] = s;
            }
            return z;
        }

        private static double[] Softmax(double[] logits, double temperature)
        {
            int n = logits.Length;
            double max = double.NegativeInfinity;
            double[] z = new double[n];
            for (int i = 0; i < n; i++)
            {
                z[i] = logits[i] / temperature;
                if (z[i] > max) max = z[i];
            }
            double sum = 0.0;
            double[] e = new double[n];
            for (int i = 0; i < n; i++)
            {
                e[i] = Math.Exp(z[i] - max);
                sum += e[i];
            }
            for (int i = 0; i < n; i++) e[i] /= sum;
            return e;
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
            i++;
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
            i++;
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
            i++;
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
            string token = s.Substring(start, i - start);
            double v;
            // Windows PowerShell 5.1 runs on .NET Framework, whose double.Parse can be off by
            // 1 ULP for some decimal literals (e.g. 0.00793562). Parse to decimal first (exact
            // for every JSON number this model uses) and convert once to the nearest double so
            // the parsed values and the model hash match Python's float() bit-for-bit.
            decimal dv;
            if (decimal.TryParse(token, NumberStyles.Float, CultureInfo.InvariantCulture, out dv))
            {
                v = (double)dv;
                if (dv == 0m && token.Length > 0 && token[0] == '-') v = -0.0;
            }
            else if (!double.TryParse(token, NumberStyles.Float, CultureInfo.InvariantCulture, out v))
                throw new FormatException("invalid number at " + start);
            return v;
        }
    }
}
