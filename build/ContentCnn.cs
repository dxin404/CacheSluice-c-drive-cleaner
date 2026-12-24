using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Security.Cryptography;
using System.Text;

namespace CacheSluice
{
    public sealed class ContentPrediction
    {
        public bool Ok;
        public bool Neutral;
        public string Error;
        public string ModelVersion;
        public string ContentClass;
        public string Safety;
        public double ClassConfidence;
        public double SafetyConfidence;
        public double CleanScore;
        public double BlockProbability;
        public double ReviewProbability;
        public double[] ClassProbs;
        public double[] SafetyProbs;
        public double[] AvgProbs;
        public double[] FineProbs;
        public double LatencyMs;
        public int SampledBytes;
        public bool CascadeSkipped;

        public ContentPrediction Clone()
        {
            ContentPrediction c = (ContentPrediction)MemberwiseClone();
            if (ClassProbs != null) c.ClassProbs = (double[])ClassProbs.Clone();
            if (SafetyProbs != null) c.SafetyProbs = (double[])SafetyProbs.Clone();
            if (AvgProbs != null) c.AvgProbs = (double[])AvgProbs.Clone();
            if (FineProbs != null) c.FineProbs = (double[])FineProbs.Clone();
            return c;
        }
    }

    internal sealed class CnnTensorV3
    {
        public string Name;
        public int[] Shape;
        public double[] Scales;
        public double[] W;
        public double[] Bias;
        public byte[] RawWeights;
    }

    internal sealed class LoadedModelV3
    {
        public bool Ok;
        public string Error;
        public string ModelVersion;
        public string Architecture;
        public string ModelType;
        public double ThClean, ThBlock, ThConf, ThEntropy;
        public double TempFine, TempFeat;
        public double CnnWeight;
        public bool CascadeEnabled;
        public double CascadeThreshold;
        public string FeatureMode;
        public string[] ClassLabels;
        public string[] FineLabels;
        public int[] FineToClass;
        public string FeatureKind;
        public int FeatureDim;
        public string[] FeatureMagics;
        public string[] FeatureKeywords;
        public byte[][] FeatureKeywordBytes;
        public double[] FeatureMean;
        public double[] FeatureSd;
        public CnnTensorV3 Embed, SegEmbed, Stem, Head, FeatHead;
        public CnnTensorV3[] BlockDw, BlockSe1, BlockSe2, BlockPw;
        public string FilePath;
        public string ModelHash;
    }

    /// <summary>
    /// Pure C# in-process inference for the KB-level content model v3
    /// (config/cache-content-cnn.json, architecture byte-seg-conv1d-v3):
    /// 1D byte+segment embedding CNN, no safety head, derived safety rule,
    /// per-channel int8, feature-first cascade and content-hash prediction cache.
    /// </summary>
    public static class ContentCnn
    {
        public const int SampleBytes = 4096;
        public const int Segments = 4;
        public const int SegmentBytes = 1024;
        public const int BlockBytes = 1024;
        public const int ModelSchemaVersion = 3;
        public const string ModelArchitecture = "byte-seg-conv1d-v3";
        public const string ModelTypeName = "kb-byte-seg-cnn1d";
        private const int EmbDim = 12, SegEmbDim = 4, StemOut = 32, StemK = 8, DwK = 5;
        private const int FineCount = 22;
        private const int PredictCacheCapacity = 512;

        private static readonly string[] ExpectedClassLabels = { "cache_artifact", "unknown", "user_data" };
        private static readonly string[] ExpectedFineLabels =
        {
            "cache_chromium_index", "cache_chromium_data", "cache_leveldb", "cache_sqlite",
            "cache_shader", "cache_dump", "cache_package", "cache_font", "cache_text", "cache_other",
            "user_browser_db", "user_chat_db", "user_personal_db", "user_local_storage", "user_config",
            "user_documents", "user_media", "user_save", "user_text",
            "unknown_random", "unknown_binary", "unknown_text"
        };
        private static readonly int[] ExpectedFineToClass = { 0,0,0,0,0,0,0,0,0,0, 2,2,2,2,2,2,2,2,2, 1,1,1 };
        private static readonly int[][] ExpectedBlocks =
        {
            new int[] { 32, 48, 2, 8 },
            new int[] { 48, 64, 2, 12 },
            new int[] { 64, 96, 2, 16 },
        };
        private static readonly string[] KnownMagicNames =
        {
            "7z", "ar", "chromium_index", "chromium_simple", "dxbc", "dxil", "elf", "gzip", "html", "jpg",
            "json", "leveldb_table", "macho", "mdmp", "mz", "otf", "pdf", "png", "rar", "sqlite",
            "sqlite_wal", "ttf", "v8", "wasm", "woff", "woff2", "xml", "zip"
        };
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

        private static readonly object CacheLock = new object();
        private static readonly Dictionary<string, LoadedModelV3> ModelCache = new Dictionary<string, LoadedModelV3>();
        private static readonly Dictionary<string, ContentPrediction> PredictCache = new Dictionary<string, ContentPrediction>();
        private static readonly byte[] HashDomain = Encoding.UTF8.GetBytes("cache-content-cnn/model-hash/v3");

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

        private static LoadedModelV3 Failure(string error, string version)
        {
            LoadedModelV3 m = new LoadedModelV3();
            m.Ok = false;
            m.Error = error ?? "";
            m.ModelVersion = version ?? "";
            return m;
        }

        internal static LoadedModelV3 LoadModel(string modelPath)
        {
            if (string.IsNullOrEmpty(modelPath)) return Failure("model-missing", "");
            string full;
            try { full = Path.GetFullPath(modelPath); } catch { return Failure("model-invalid-path", ""); }
            string stamp;
            try
            {
                if (!File.Exists(full)) return Failure("model-missing", "");
                stamp = File.GetLastWriteTimeUtc(full).Ticks.ToString(CultureInfo.InvariantCulture);
                string key = full + "|" + stamp;
                lock (CacheLock)
                {
                    LoadedModelV3 cached;
                    if (ModelCache.TryGetValue(key, out cached)) return cached;
                }
                string text = File.ReadAllText(full, Encoding.UTF8);
                LoadedModelV3 parsed = ParseModel(text, full);
                lock (CacheLock)
                {
                    ModelCache[key] = parsed;
                    if (ModelCache.Count > 16) ModelCache.Clear();
                }
                return parsed;
            }
            catch (Exception ex) { return Failure("model-read-error: " + ex.Message, ""); }
        }

        private static bool TryGet(Dictionary<string, object> d, string key, out object value)
        {
            if (d != null && d.TryGetValue(key, out value)) return true;
            value = null;
            return false;
        }

        private static double ToDouble(object o, double fallback)
        {
            if (o is double) return (double)o;
            if (o is long) return (double)(long)o;
            if (o is int) return (double)(int)o;
            return fallback;
        }

        private static int ToInt(object o, int fallback)
        {
            if (o is double) { double v = (double)o; if (v == Math.Floor(v) && v >= int.MinValue && v <= int.MaxValue) return (int)v; return fallback; }
            if (o is long) return (int)(long)o;
            return fallback;
        }

        private static bool ToBool(object o, bool fallback) { return o is bool ? (bool)o : fallback; }

        private static double[] ParseNumberArray(object obj, int expected, string what, out string error)
        {
            error = null;
            List<object> list = obj as List<object>;
            if (list == null || list.Count != expected) { error = what + " length"; return null; }
            double[] a = new double[expected];
            for (int i = 0; i < expected; i++)
            {
                double v = ToDouble(list[i], double.NaN);
                if (double.IsNaN(v) || double.IsInfinity(v)) { error = what + " value"; return null; }
                a[i] = v;
            }
            return a;
        }

        private static CnnTensorV3 ParseTensor(object obj, string expectName, int[] expectShape, bool requireBias, out string error)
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
            string err;
            double[] scales = ParseNumberArray(d.ContainsKey("scales") ? d["scales"] : null, shape[0], "tensor scales " + expectName, out err);
            if (scales == null) { error = err; return null; }
            for (int i = 0; i < scales.Length; i++) { if (!(scales[i] > 0.0)) { error = "tensor scale " + expectName; return null; } }
            string wb = (d.ContainsKey("weights") && d["weights"] is string) ? (string)d["weights"] : "";
            byte[] raw;
            try { raw = Convert.FromBase64String(wb); } catch { error = "tensor weights " + expectName; return null; }
            if ((long)raw.Length != count) { error = "tensor weight count " + expectName; return null; }
            double[] bias;
            if (requireBias)
            {
                bias = ParseNumberArray(d.ContainsKey("bias") ? d["bias"] : null, shape[0], "tensor bias " + expectName, out err);
                if (bias == null) { error = err; return null; }
            }
            else bias = new double[0];
            double[] w = new double[raw.Length];
            int rows = shape[0];
            long perRow = raw.Length / rows;
            for (int o = 0; o < rows; o++)
            {
                double s = scales[o];
                long baseIdx = (long)o * perRow;
                for (long i = 0; i < perRow; i++) w[baseIdx + i] = (double)((sbyte)raw[baseIdx + i]) * s;
            }
            CnnTensorV3 t = new CnnTensorV3();
            t.Name = name; t.Shape = shape; t.Scales = scales; t.W = w; t.Bias = bias; t.RawWeights = raw;
            return t;
        }

        private static CnnTensorV3 ParseEmbedding(object obj, string expectName, int[] expectShape, out string error)
        {
            error = null;
            Dictionary<string, object> d = obj as Dictionary<string, object>;
            if (d == null) { error = "embedding object " + expectName; return null; }
            string name = (d.ContainsKey("name") && d["name"] is string) ? (string)d["name"] : "";
            if (name != expectName) { error = "embedding name " + expectName; return null; }
            List<object> shapeList = d.ContainsKey("shape") ? d["shape"] as List<object> : null;
            if (shapeList == null || shapeList.Count != 2) { error = "embedding shape " + expectName; return null; }
            int rows = ToInt(shapeList[0], -1), cols = ToInt(shapeList[1], -1);
            if (rows != expectShape[0] || cols != expectShape[1]) { error = "embedding shape " + expectName; return null; }
            string err;
            double[] scales = ParseNumberArray(d.ContainsKey("scales") ? d["scales"] : null, cols, "embedding scales " + expectName, out err);
            if (scales == null) { error = err; return null; }
            for (int i = 0; i < scales.Length; i++) { if (!(scales[i] > 0.0)) { error = "embedding scale " + expectName; return null; } }
            string wb = (d.ContainsKey("weights") && d["weights"] is string) ? (string)d["weights"] : "";
            byte[] raw;
            try { raw = Convert.FromBase64String(wb); } catch { error = "embedding weights " + expectName; return null; }
            if (raw.Length != rows * cols) { error = "embedding weight count " + expectName; return null; }
            double[] w = new double[raw.Length];
            for (int r = 0; r < rows; r++)
                for (int c = 0; c < cols; c++)
                    w[r * cols + c] = (double)((sbyte)raw[r * cols + c]) * scales[c];
            CnnTensorV3 t = new CnnTensorV3();
            t.Name = name; t.Shape = new int[] { rows, cols }; t.Scales = scales; t.W = w; t.Bias = new double[0]; t.RawWeights = raw;
            return t;
        }

        private static void WriteInt32LE(Stream s, int v)
        {
            s.WriteByte((byte)(v & 0xFF)); s.WriteByte((byte)((v >> 8) & 0xFF));
            s.WriteByte((byte)((v >> 16) & 0xFF)); s.WriteByte((byte)((v >> 24) & 0xFF));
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

        private static void HashTensor(SHA256 sha, CnnTensorV3 t)
        {
            using (MemoryStream ms = new MemoryStream())
            {
                WriteText(ms, "tensor:" + t.Name); ms.WriteByte(0);
                WriteInt32LE(ms, t.Shape.Length);
                foreach (int v in t.Shape) WriteInt32LE(ms, v);
                WriteInt32LE(ms, t.Scales.Length);
                foreach (double v in t.Scales) WriteDoubleLE(ms, v);
                WriteInt32LE(ms, t.RawWeights.Length);
                ms.Write(t.RawWeights, 0, t.RawWeights.Length);
                WriteInt32LE(ms, t.Bias.Length);
                foreach (double v in t.Bias) WriteDoubleLE(ms, v);
                byte[] buf = ms.ToArray();
                sha.TransformBlock(buf, 0, buf.Length, null, 0);
            }
        }

        private static IEnumerable<CnnTensorV3> TensorOrder(LoadedModelV3 m)
        {
            yield return m.Embed;
            yield return m.SegEmbed;
            yield return m.Stem;
            for (int i = 0; i < m.BlockDw.Length; i++)
            {
                yield return m.BlockDw[i]; yield return m.BlockSe1[i]; yield return m.BlockSe2[i]; yield return m.BlockPw[i];
            }
            yield return m.Head;
            yield return m.FeatHead;
        }

        private static string ComputeModelHash(LoadedModelV3 m)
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
                    WriteText(ms, "fine:" + string.Join(",", m.FineLabels)); ms.WriteByte(0);
                    WriteText(ms, "fineToClass:" + string.Join(",", Array.ConvertAll(m.FineToClass, x => x.ToString(CultureInfo.InvariantCulture)))); ms.WriteByte(0);
                    string[] thKeys = { "block", "clean", "conf", "entropy" };
                    foreach (string k in thKeys)
                    {
                        double v = k == "block" ? m.ThBlock : k == "clean" ? m.ThClean : k == "conf" ? m.ThConf : m.ThEntropy;
                        WriteText(ms, "threshold:" + k); ms.WriteByte(0); WriteDoubleLE(ms, v);
                    }
                    string[] tKeys = { "feat", "fine" };
                    foreach (string k in tKeys)
                    {
                        double v = k == "fine" ? m.TempFine : m.TempFeat;
                        WriteText(ms, "temperature:" + k); ms.WriteByte(0); WriteDoubleLE(ms, v);
                    }
                    WriteText(ms, "cnnWeight"); ms.WriteByte(0); WriteDoubleLE(ms, m.CnnWeight);
                    WriteText(ms, "featureMode:" + m.FeatureMode); ms.WriteByte(0);
                    WriteText(ms, "cascade"); ms.WriteByte(0);
                    ms.WriteByte((byte)(m.CascadeEnabled ? 1 : 0)); WriteDoubleLE(ms, m.CascadeThreshold);
                    WriteText(ms, "features:kind:" + m.FeatureKind); ms.WriteByte(0);
                    WriteInt32LE(ms, m.FeatureDim);
                    WriteText(ms, "features:magics:" + string.Join(",", m.FeatureMagics)); ms.WriteByte(0);
                    WriteText(ms, "features:keywords:" + string.Join(",", m.FeatureKeywords)); ms.WriteByte(0);
                    WriteText(ms, "features:mean"); ms.WriteByte(0); WriteInt32LE(ms, m.FeatureMean.Length);
                    foreach (double v in m.FeatureMean) WriteDoubleLE(ms, v);
                    WriteText(ms, "features:sd"); ms.WriteByte(0); WriteInt32LE(ms, m.FeatureSd.Length);
                    foreach (double v in m.FeatureSd) WriteDoubleLE(ms, v);
                    byte[] buf = ms.ToArray();
                    sha.TransformBlock(buf, 0, buf.Length, null, 0);
                }
                foreach (CnnTensorV3 t in TensorOrder(m)) HashTensor(sha, t);
                sha.TransformFinalBlock(new byte[0], 0, 0);
                byte[] dg = sha.Hash;
                StringBuilder sb = new StringBuilder();
                for (int i = 0; i < dg.Length; i++) sb.Append(dg[i].ToString("x2", CultureInfo.InvariantCulture));
                return sb.ToString();
            }
        }

        private static LoadedModelV3 ParseModel(string text, string fullPath)
        {
            Dictionary<string, object> root = MiniJson.Parse(text) as Dictionary<string, object>;
            if (root == null) return Failure("model-incompatible: root", "");
            string version = (root.ContainsKey("modelVersion") && root["modelVersion"] is string) ? (string)root["modelVersion"] : "";
            string modelType = (root.ContainsKey("modelType") && root["modelType"] is string) ? (string)root["modelType"] : "";
            string arch = (root.ContainsKey("architecture") && root["architecture"] is string) ? (string)root["architecture"] : "";
            if (ToInt(root.ContainsKey("schemaVersion") ? root["schemaVersion"] : null, -1) != ModelSchemaVersion)
                return Failure("model-incompatible: schemaVersion", version);
            if (arch != ModelArchitecture) return Failure("model-incompatible: architecture", version);
            if (modelType != ModelTypeName) return Failure("model-incompatible: modelType", version);
            if (ToInt(root.ContainsKey("inputBytes") ? root["inputBytes"] : null, -1) != SampleBytes ||
                ToInt(root.ContainsKey("segments") ? root["segments"] : null, -1) != Segments ||
                ToInt(root.ContainsKey("segmentBytes") ? root["segmentBytes"] : null, -1) != SegmentBytes)
                return Failure("model-incompatible: input shape", version);
            if (!ToBool(root.ContainsKey("experimental") ? root["experimental"] : null, false) ||
                !ToBool(root.ContainsKey("advisoryOnly") ? root["advisoryOnly"] : null, false))
                return Failure("model-incompatible: advisory flags", version);

            LoadedModelV3 m = new LoadedModelV3();
            m.ModelVersion = version; m.Architecture = arch; m.ModelType = modelType; m.FilePath = fullPath;

            object labelsObj;
            if (!TryGet(root, "labels", out labelsObj)) return Failure("model-incompatible: labels", version);
            Dictionary<string, object> labels = labelsObj as Dictionary<string, object>;
            List<object> cls = (labels != null && labels.ContainsKey("class")) ? labels["class"] as List<object> : null;
            List<object> fine = (labels != null && labels.ContainsKey("fine")) ? labels["fine"] as List<object> : null;
            List<object> fmap = (labels != null && labels.ContainsKey("fineToClass")) ? labels["fineToClass"] as List<object> : null;
            if (cls == null || cls.Count != 3 || fine == null || fine.Count != FineCount || fmap == null || fmap.Count != FineCount)
                return Failure("model-incompatible: label count", version);
            if (labels.ContainsKey("safety") || labels.ContainsKey("safetyLabels"))
                return Failure("model-incompatible: safety head labels must not exist in v3", version);
            m.ClassLabels = ExpectedClassLabels;
            m.FineLabels = new string[FineCount]; m.FineToClass = new int[FineCount];
            for (int i = 0; i < 3; i++)
                if (!(cls[i] is string) || (string)cls[i] != ExpectedClassLabels[i]) return Failure("model-incompatible: class label order", version);
            for (int i = 0; i < FineCount; i++)
            {
                if (!(fine[i] is string) || (string)fine[i] != ExpectedFineLabels[i]) return Failure("model-incompatible: fine label order", version);
                if (ToInt(fmap[i], -1) != ExpectedFineToClass[i]) return Failure("model-incompatible: fineToClass", version);
                m.FineLabels[i] = (string)fine[i]; m.FineToClass[i] = ExpectedFineToClass[i];
            }

            object thObj;
            if (!TryGet(root, "thresholds", out thObj)) return Failure("model-incompatible: thresholds", version);
            Dictionary<string, object> th = thObj as Dictionary<string, object>;
            if (th == null) return Failure("model-incompatible: thresholds", version);
            m.ThClean = ToDouble(th.ContainsKey("clean") ? th["clean"] : null, -1.0);
            m.ThBlock = ToDouble(th.ContainsKey("block") ? th["block"] : null, -1.0);
            m.ThConf = ToDouble(th.ContainsKey("conf") ? th["conf"] : null, -1.0);
            m.ThEntropy = ToDouble(th.ContainsKey("entropy") ? th["entropy"] : null, -1.0);
            if (!(m.ThClean > 0.0 && m.ThClean < 1.0) || !(m.ThBlock > 0.0 && m.ThBlock < 1.0) ||
                !(m.ThConf > 0.0 && m.ThConf < 1.0) || !(m.ThEntropy > 0.0 && m.ThEntropy <= 1.0))
                return Failure("model-incompatible: thresholds", version);

            object tempObj;
            if (!TryGet(root, "temperature", out tempObj)) return Failure("model-incompatible: temperature", version);
            Dictionary<string, object> temp = tempObj as Dictionary<string, object>;
            if (temp == null) return Failure("model-incompatible: temperature", version);
            m.TempFine = ToDouble(temp.ContainsKey("fine") ? temp["fine"] : null, -1.0);
            m.TempFeat = ToDouble(temp.ContainsKey("feat") ? temp["feat"] : null, -1.0);
            if (!(m.TempFine > 0.0 && m.TempFine < 10.0) || !(m.TempFeat > 0.0 && m.TempFeat < 10.0))
                return Failure("model-incompatible: temperature", version);

            m.CnnWeight = ToDouble(root.ContainsKey("cnnWeight") ? root["cnnWeight"] : null, -1.0);
            if (double.IsNaN(m.CnnWeight) || m.CnnWeight < 0.0 || m.CnnWeight > 1.0)
                return Failure("model-incompatible: cnnWeight", version);
            string fmode = (root.ContainsKey("featureMode") && root["featureMode"] is string) ? (string)root["featureMode"] : "";
            if (fmode != "base" && fmode != "none") return Failure("model-incompatible: featureMode", version);
            m.FeatureMode = fmode;
            object cascObj;
            if (!TryGet(root, "cascade", out cascObj)) return Failure("model-incompatible: cascade", version);
            Dictionary<string, object> casc = cascObj as Dictionary<string, object>;
            if (casc == null) return Failure("model-incompatible: cascade", version);
            m.CascadeEnabled = ToBool(casc.ContainsKey("enabled") ? casc["enabled"] : null, false);
            m.CascadeThreshold = ToDouble(casc.ContainsKey("threshold") ? casc["threshold"] : null, -1.0);
            if (!(m.CascadeThreshold > 0.0 && m.CascadeThreshold <= 1.0)) return Failure("model-incompatible: cascade threshold", version);

            object cfObj;
            if (!TryGet(root, "features", out cfObj)) return Failure("model-incompatible: features", version);
            Dictionary<string, object> cf = cfObj as Dictionary<string, object>;
            if (cf == null) return Failure("model-incompatible: features", version);
            string fk = (cf.ContainsKey("kind") && cf["kind"] is string) ? (string)cf["kind"] : "";
            bool structured = fk == "handcrafted-content-v3-structured";
            if (fk != "handcrafted-content-v3" && !structured) return Failure("model-incompatible: feature kind", version);
            int fdim = ToInt(cf.ContainsKey("dim") ? cf["dim"] : null, -1);
            List<object> magics = cf.ContainsKey("magics") ? cf["magics"] as List<object> : null;
            List<object> kws = cf.ContainsKey("keywords") ? cf["keywords"] as List<object> : null;
            List<object> mean = cf.ContainsKey("mean") ? cf["mean"] as List<object> : null;
            List<object> sd = cf.ContainsKey("sd") ? cf["sd"] as List<object> : null;
            if (magics == null || kws == null || mean == null || sd == null) return Failure("model-incompatible: feature lists", version);
            if (magics.Count != KnownMagicNames.Length) return Failure("model-incompatible: feature list size", version);
            // v3: 9 scalars + 28 magics + 63 keywords + 16 histogram bins (116)
            // v3-structured (keyword-ablation): 9 + 28 + 0 keywords + 16 bins (53)
            if (structured) { if (kws.Count != 0 || fdim != 53) return Failure("model-incompatible: feature dim", version); }
            else { if (kws.Count != 63 || fdim != 116) return Failure("model-incompatible: feature dim", version); }
            m.FeatureKind = fk; m.FeatureDim = fdim;
            m.FeatureMagics = new string[magics.Count];
            bool[] seen = new bool[KnownMagicNames.Length];
            for (int i = 0; i < magics.Count; i++)
            {
                string s = magics[i] as string;
                int ki = s == null ? -1 : Array.IndexOf(KnownMagicNames, s);
                if (ki < 0 || seen[ki]) return Failure("model-incompatible: feature magic", version);
                seen[ki] = true; m.FeatureMagics[i] = s;
            }
            m.FeatureKeywords = new string[kws.Count];
            m.FeatureKeywordBytes = new byte[kws.Count][];
            for (int i = 0; i < kws.Count; i++)
            {
                string s = kws[i] as string;
                if (s == null || s.Length < 1 || s.Length > 64 || s.IndexOf(',') >= 0) return Failure("model-incompatible: feature keyword", version);
                for (int j = 0; j < s.Length; j++) if (s[j] < 0x20 || s[j] > 0x7e) return Failure("model-incompatible: feature keyword", version);
                m.FeatureKeywords[i] = s;
                m.FeatureKeywordBytes[i] = LowerAscii(Encoding.ASCII.GetBytes(s));
            }
            if (mean.Count != fdim || sd.Count != fdim) return Failure("model-incompatible: feature norm length", version);
            m.FeatureMean = new double[fdim]; m.FeatureSd = new double[fdim];
            for (int i = 0; i < fdim; i++)
            {
                double mv = ToDouble(mean[i], double.NaN), sv = ToDouble(sd[i], double.NaN);
                if (double.IsNaN(mv) || double.IsInfinity(mv) || double.IsNaN(sv) || double.IsInfinity(sv) || !(sv > 0.0))
                    return Failure("model-incompatible: feature norm", version);
                m.FeatureMean[i] = mv; m.FeatureSd[i] = sv;
            }

            string err;
            object eo;
            if (!TryGet(root, "embedding", out eo)) return Failure("model-incompatible: embedding", version);
            m.Embed = ParseEmbedding(eo, "embed", new int[] { 256, EmbDim }, out err);
            if (m.Embed == null) return Failure("model-incompatible: " + err, version);
            if (!TryGet(root, "segmentEmbedding", out eo)) return Failure("model-incompatible: segmentEmbedding", version);
            m.SegEmbed = ParseEmbedding(eo, "seg_embed", new int[] { Segments, SegEmbDim }, out err);
            if (m.SegEmbed == null) return Failure("model-incompatible: " + err, version);
            if (!TryGet(root, "stem", out eo)) return Failure("model-incompatible: stem", version);
            m.Stem = ParseTensor(eo, "stem", new int[] { StemOut, EmbDim + SegEmbDim, StemK }, true, out err);
            if (m.Stem == null) return Failure("model-incompatible: " + err, version);
            Dictionary<string, object> stemD = eo as Dictionary<string, object>;
            if (ToInt(stemD.ContainsKey("stride") ? stemD["stride"] : null, -1) != StemK || ToInt(stemD.ContainsKey("pad") ? stemD["pad"] : null, -1) != 0)
                return Failure("model-incompatible: stem op", version);

            object blocksObj;
            if (!TryGet(root, "blocks", out blocksObj)) return Failure("model-incompatible: blocks", version);
            List<object> blocks = blocksObj as List<object>;
            if (blocks == null || blocks.Count != ExpectedBlocks.Length) return Failure("model-incompatible: block count", version);
            m.BlockDw = new CnnTensorV3[blocks.Count]; m.BlockSe1 = new CnnTensorV3[blocks.Count];
            m.BlockSe2 = new CnnTensorV3[blocks.Count]; m.BlockPw = new CnnTensorV3[blocks.Count];
            for (int bi = 0; bi < blocks.Count; bi++)
            {
                Dictionary<string, object> bd = blocks[bi] as Dictionary<string, object>;
                if (bd == null) return Failure("model-incompatible: block object", version);
                int[] ex = ExpectedBlocks[bi];
                string nm = "block" + (bi + 1);
                if ((bd.ContainsKey("name") && bd["name"] is string ? (string)bd["name"] : "") != nm) return Failure("model-incompatible: block name", version);
                if (ToInt(bd.ContainsKey("in") ? bd["in"] : null, -1) != ex[0] || ToInt(bd.ContainsKey("out") ? bd["out"] : null, -1) != ex[1] ||
                    ToInt(bd.ContainsKey("stride") ? bd["stride"] : null, -1) != ex[2] || ToInt(bd.ContainsKey("seHidden") ? bd["seHidden"] : null, -1) != ex[3] ||
                    ToInt(bd.ContainsKey("kernel") ? bd["kernel"] : null, -1) != DwK || ToInt(bd.ContainsKey("pad") ? bd["pad"] : null, -1) != 2)
                    return Failure("model-incompatible: block spec " + nm, version);
                object sub;
                if (!TryGet(bd, "dw", out sub)) return Failure("model-incompatible: block dw", version);
                m.BlockDw[bi] = ParseTensor(sub, nm + ".dw", new int[] { ex[0], 1, DwK }, true, out err);
                if (m.BlockDw[bi] == null) return Failure("model-incompatible: " + err, version);
                if (!TryGet(bd, "se1", out sub)) return Failure("model-incompatible: block se1", version);
                m.BlockSe1[bi] = ParseTensor(sub, nm + ".se1", new int[] { ex[3], ex[0] }, true, out err);
                if (m.BlockSe1[bi] == null) return Failure("model-incompatible: " + err, version);
                if (!TryGet(bd, "se2", out sub)) return Failure("model-incompatible: block se2", version);
                m.BlockSe2[bi] = ParseTensor(sub, nm + ".se2", new int[] { ex[0], ex[3] }, true, out err);
                if (m.BlockSe2[bi] == null) return Failure("model-incompatible: " + err, version);
                if (!TryGet(bd, "pw", out sub)) return Failure("model-incompatible: block pw", version);
                m.BlockPw[bi] = ParseTensor(sub, nm + ".pw", new int[] { ex[1], ex[0], 1 }, true, out err);
                if (m.BlockPw[bi] == null) return Failure("model-incompatible: " + err, version);
            }
            if (!TryGet(root, "head", out eo)) return Failure("model-incompatible: head", version);
            m.Head = ParseTensor(eo, "head_fine", new int[] { FineCount, 192 }, true, out err);
            if (m.Head == null) return Failure("model-incompatible: " + err, version);
            if (!TryGet(root, "featureHead", out eo)) return Failure("model-incompatible: featureHead", version);
            m.FeatHead = ParseTensor(eo, "feat_fine", new int[] { FineCount, fdim }, true, out err);
            if (m.FeatHead == null) return Failure("model-incompatible: " + err, version);

            string declared = (root.ContainsKey("modelHash") && root["modelHash"] is string) ? (string)root["modelHash"] : "";
            if (declared.Length != 64) return Failure("model-hash-mismatch", version);
            m.ModelHash = ComputeModelHash(m);
            if (!string.Equals(m.ModelHash, declared, StringComparison.OrdinalIgnoreCase)) return Failure("model-hash-mismatch", version);
            m.Ok = true;
            return m;
        }

        private static bool IsAsciiWs(byte b) { return b == 32 || (b >= 9 && b <= 13); }

        private static byte[] LowerAscii(byte[] s)
        {
            byte[] r = new byte[s.Length];
            for (int i = 0; i < s.Length; i++) { byte b = s[i]; r[i] = (b >= 65 && b <= 90) ? (byte)(b + 32) : b; }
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
                for (int i = 0; i < pat.Length; i++) if (s[i] != pat[i]) { ok = false; break; }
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
                case "html": return IndexOfBytes(low, PatDoctype, 0, Math.Min(256, n)) >= 0 || IndexOfBytes(low, PatHtml, 0, Math.Min(256, n)) >= 0;
                case "jpg": return StartsWithBytes(input, PatJpg);
                case "json":
                    {
                        int f = 0;
                        while (f < n && IsAsciiWs(input[f])) f++;
                        return f < n && (input[f] == (byte)'{' || input[f] == (byte)'[') && printable > 0.85;
                    }
                case "leveldb_table": return IndexOfBytes(input, PatLeveldb, Math.Max(0, n - 64), n) >= 0;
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
                case "v8": return StartsWithBytes(input, PatV8CC) || IndexOfBytes(input, PatV8Code, 0, Math.Min(256, n)) >= 0;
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
                case "zip": return StartsWithBytes(input, PatZip1, PatZip2);
                default: return false;
            }
        }

        private static double[] ContentFeatureVector(byte[] input, LoadedModelV3 model)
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
                if (counts[i] > 0) { double p = counts[i] / nD; h -= p * (Math.Log(p) / log2); }
            }
            double entropy = h / 8.0;
            double printable = printableCount / nD;
            int tz = 0;
            for (int i = n - 1; i >= 0 && input[i] == 0; i--) tz++;
            byte[] low = LowerAscii(input);
            double[] f = new double[model.FeatureDim];
            f[0] = entropy; f[1] = printable; f[2] = nul / nD; f[3] = high / nD;
            f[4] = alpha / nD; f[5] = digit / nD; f[6] = spaces / nD; f[7] = newline / nD;
            f[8] = tz / nD;
            int idx = 9;
            for (int i = 0; i < model.FeatureMagics.Length; i++) f[idx++] = CheckMagic(model.FeatureMagics[i], input, low, printable) ? 1.0 : 0.0;
            byte[][] kws = model.FeatureKeywordBytes;
            for (int i = 0; i < kws.Length; i++) f[idx++] = IndexOfBytes(low, kws[i], 0, low.Length) >= 0 ? 1.0 : 0.0;
            int[] hist = new int[16];
            for (int i = 0; i < n; i++) hist[input[i] >> 4]++;
            for (int i = 0; i < 16; i++) f[idx++] = hist[i] / nD;
            for (int i = 0; i < model.FeatureDim; i++) f[i] = (f[i] - model.FeatureMean[i]) / model.FeatureSd[i];
            return f;
        }

        private static double[] Dense(double[] input, CnnTensorV3 t, int O)
        {
            int D = t.Shape[1];
            if (input.Length != D) throw new InvalidOperationException("linear shape mismatch");
            double[] z = new double[O];
            for (int o = 0; o < O; o++)
            {
                double s = t.Bias[o];
                int wb = o * D;
                for (int i = 0; i < D; i++) s += t.W[wb + i] * input[i];
                z[o] = s;
            }
            return z;
        }

        private static double[] Softmax(double[] logits, double temperature)
        {
            int n = logits.Length;
            double max = double.NegativeInfinity;
            double[] z = new double[n];
            for (int i = 0; i < n; i++) { z[i] = logits[i] / temperature; if (z[i] > max) max = z[i]; }
            double sum = 0.0;
            double[] e = new double[n];
            for (int i = 0; i < n; i++) { e[i] = Math.Exp(z[i] - max); sum += e[i]; }
            for (int i = 0; i < n; i++) e[i] /= sum;
            return e;
        }

        private static double[] CnnLogits(byte[] input, LoadedModelV3 m)
        {
            int Cin = EmbDim + SegEmbDim;
            double[] h = new double[Cin * SampleBytes];
            double[] emb = m.Embed.W, seg = m.SegEmbed.W;
            for (int pos = 0; pos < SampleBytes; pos++)
            {
                int v = input[pos];
                int segId = pos >> 10;
                int eb = v * EmbDim, sb = segId * SegEmbDim;
                for (int c = 0; c < EmbDim; c++) h[c * SampleBytes + pos] = emb[eb + c];
                for (int c = 0; c < SegEmbDim; c++) h[(EmbDim + c) * SampleBytes + pos] = seg[sb + c];
            }
            int L0 = SampleBytes / StemK;
            double[] stem = m.Stem.W;
            double[] a = new double[StemOut * L0];
            for (int o = 0; o < StemOut; o++)
            {
                double bias = m.Stem.Bias[o];
                int wb = o * Cin * StemK;
                int yb = o * L0;
                for (int p = 0; p < L0; p++)
                {
                    double sum = bias;
                    int pb = p * StemK;
                    for (int c = 0; c < Cin; c++)
                    {
                        int xb = c * SampleBytes + pb;
                        int wc = wb + c * StemK;
                        for (int k = 0; k < StemK; k++) sum += stem[wc + k] * h[xb + k];
                    }
                    a[yb + p] = sum > 0.0 ? sum : 0.0;
                }
            }
            double[] cur = a; int C = StemOut; int L = L0;
            for (int bi = 0; bi < m.BlockDw.Length; bi++)
            {
                int[] ex = ExpectedBlocks[bi];
                int inC = ex[0], outC = ex[1], stride = ex[2], seH = ex[3];
                CnnTensorV3 dw = m.BlockDw[bi], se1 = m.BlockSe1[bi], se2 = m.BlockSe2[bi], pw = m.BlockPw[bi];
                int Lo = (L + 4 - DwK) / stride + 1;
                double[] d = new double[inC * Lo];
                for (int c = 0; c < inC; c++)
                {
                    int wb = c * DwK; double bias = dw.Bias[c]; int xb = c * L; int yb = c * Lo;
                    for (int o = 0; o < Lo; o++)
                    {
                        double sum = bias;
                        int start = o * stride - 2;
                        for (int t = 0; t < DwK; t++)
                        {
                            int xi = start + t;
                            if (xi >= 0 && xi < L) sum += dw.W[wb + t] * cur[xb + xi];
                        }
                        d[yb + o] = sum > 0.0 ? sum : 0.0;
                    }
                }
                double[] s = new double[inC];
                for (int c = 0; c < inC; c++)
                {
                    double sum = 0.0; int xb = c * Lo;
                    for (int i = 0; i < Lo; i++) sum += d[xb + i];
                    s[c] = sum / Lo;
                }
                double[] h1 = new double[seH];
                for (int j = 0; j < seH; j++)
                {
                    double sum = se1.Bias[j]; int wb = j * inC;
                    for (int c = 0; c < inC; c++) sum += se1.W[wb + c] * s[c];
                    h1[j] = sum > 0.0 ? sum : 0.0;
                }
                double[] g = new double[inC];
                for (int c = 0; c < inC; c++)
                {
                    double sum = se2.Bias[c]; int wb = c * seH;
                    for (int j = 0; j < seH; j++) sum += se2.W[wb + j] * h1[j];
                    g[c] = 1.0 / (1.0 + Math.Exp(-sum));
                }
                for (int c = 0; c < inC; c++) { double gc = g[c]; int xb = c * Lo; for (int i = 0; i < Lo; i++) d[xb + i] *= gc; }
                double[] p = new double[outC * Lo];
                for (int o = 0; o < outC; o++)
                {
                    double bias = pw.Bias[o]; int wb = o * inC; int yb = o * Lo;
                    for (int i = 0; i < Lo; i++)
                    {
                        double sum = bias;
                        for (int c = 0; c < inC; c++) sum += pw.W[wb + c] * d[c * Lo + i];
                        p[yb + i] = sum > 0.0 ? sum : 0.0;
                    }
                }
                cur = p; C = outC; L = Lo;
            }
            double[] feat = new double[2 * C];
            for (int c = 0; c < C; c++)
            {
                double sum = 0.0, max = double.NegativeInfinity; int xb = c * L;
                for (int i = 0; i < L; i++) { double v = cur[xb + i]; sum += v; if (v > max) max = v; }
                feat[c] = sum / L; feat[C + c] = max;
            }
            return Dense(feat, m.Head, FineCount);
        }

        private static double NormalizedEntropy(double[] p)
        {
            double e = 0.0;
            for (int i = 0; i < p.Length; i++) if (p[i] > 1e-300) e -= p[i] * Math.Log(p[i]);
            e /= Math.Log(p.Length);
            if (e < 0.0) e = 0.0;
            if (e > 1.0) e = 1.0;
            return e;
        }

        private static ContentPrediction PredictWithModel(byte[] input, LoadedModelV3 m)
        {
            Stopwatch sw = Stopwatch.StartNew();
            double[] zf = null, pf = null;
            bool skipped = false;
            bool featureOnly = (m.CnnWeight == 0.0 && m.FeatureMode == "base");
            if (m.FeatureMode == "base")
            {
                double[] fv = ContentFeatureVector(input, m);
                zf = Dense(fv, m.FeatHead, FineCount);
                pf = Softmax(zf, m.TempFeat);
                double maxPf = 0.0;
                for (int i = 0; i < pf.Length; i++) if (pf[i] > maxPf) maxPf = pf[i];
                if (!featureOnly && m.CascadeEnabled && maxPf >= m.CascadeThreshold) skipped = true;
            }
            double[] p;
            if (featureOnly || skipped)
            {
                p = pf;
            }
            else
            {
                double[] zc = CnnLogits(input, m);
                double[] z = new double[FineCount];
                if (m.FeatureMode == "base") { for (int i = 0; i < FineCount; i++) z[i] = zf[i] + m.CnnWeight * zc[i]; }
                else { for (int i = 0; i < FineCount; i++) z[i] = m.CnnWeight * zc[i]; }
                p = Softmax(z, m.TempFine);
            }
            double[] pc = new double[3];
            for (int i = 0; i < FineCount; i++) pc[m.FineToClass[i]] += p[i];
            double pclean = pc[0], punknown = pc[1], puser = pc[2];
            double conf = Math.Max(pclean, Math.Max(punknown, puser));
            double ent = NormalizedEntropy(pc);
            bool isBlock = puser >= m.ThBlock;
            bool canClean = !isBlock && pclean >= m.ThClean && conf >= m.ThConf && ent <= m.ThEntropy;
            string safety; double safetyConf;
            if (isBlock) { safety = "block"; safetyConf = puser; }
            else if (canClean) { safety = "clean"; safetyConf = pclean; }
            else { safety = "review"; safetyConf = 1.0 - Math.Max(puser, pclean); if (safetyConf < 0.0) safetyConf = 0.0; if (safetyConf > 1.0) safetyConf = 1.0; }
            int clsIdx = 0;
            for (int i = 1; i < 3; i++) if (pc[i] > pc[clsIdx]) clsIdx = i;
            sw.Stop();
            ContentPrediction r = new ContentPrediction();
            r.Ok = true; r.Neutral = false; r.Error = "";
            r.ModelVersion = m.ModelVersion ?? "";
            r.ContentClass = ExpectedClassLabels[clsIdx];
            r.Safety = safety;
            r.ClassConfidence = Round4(pc[clsIdx]);
            r.SafetyConfidence = Round4(safetyConf);
            r.CleanScore = Round4(pclean);
            r.BlockProbability = Round4(puser);
            r.ReviewProbability = Round4(punknown);
            r.ClassProbs = new double[] { Round6(pc[0]), Round6(pc[1]), Round6(pc[2]) };
            r.SafetyProbs = new double[] { Round6(pclean), Round6(punknown), Round6(puser) };
            r.AvgProbs = new double[] { r.ClassProbs[0], r.ClassProbs[1], r.ClassProbs[2] };
            r.FineProbs = new double[p.Length];
            for (int i = 0; i < p.Length; i++) r.FineProbs[i] = Round6(p[i]);
            r.LatencyMs = sw.Elapsed.TotalMilliseconds;
            r.SampledBytes = SampleBytes;
            r.CascadeSkipped = skipped;
            return r;
        }

        private static ContentPrediction NeutralPrediction(LoadedModelV3 model, bool neutral, string reason)
        {
            ContentPrediction p = new ContentPrediction();
            p.Ok = false; p.Neutral = neutral; p.Error = reason ?? "";
            p.ModelVersion = model != null ? (model.ModelVersion ?? "") : "";
            p.ContentClass = ""; p.Safety = "";
            p.ClassConfidence = 0.0; p.SafetyConfidence = 0.0; p.CleanScore = 0.0;
            p.BlockProbability = 0.0; p.ReviewProbability = 0.0; p.SampledBytes = 0;
            p.CascadeSkipped = false;
            return p;
        }

        public static string GetModelVersion(string modelPath)
        {
            LoadedModelV3 m = LoadModel(modelPath);
            return (m.Ok && m.ModelVersion != null) ? m.ModelVersion : "";
        }

        private static string SampleCacheKey(LoadedModelV3 m, byte[] input)
        {
            using (SHA256 sha = SHA256.Create())
            {
                byte[] h = sha.ComputeHash(input);
                return m.ModelHash + ":" + Convert.ToBase64String(h);
            }
        }

        public static ContentPrediction ClassifyFile(string path, string modelPath)
        {
            LoadedModelV3 m = LoadModel(modelPath);
            if (!m.Ok) return NeutralPrediction(m, true, m.Error);
            byte[] sample;
            try { sample = SampleFileBytes(path); }
            catch (Exception ex) { return NeutralPrediction(m, true, "sample-read-error: " + ex.Message); }
            return ClassifySample(sample, modelPath);
        }

        public static ContentPrediction ClassifySample(byte[] sample, string modelPath)
        {
            LoadedModelV3 m = LoadModel(modelPath);
            if (!m.Ok) return NeutralPrediction(m, true, m.Error);
            try
            {
                byte[] input = new byte[SampleBytes];
                int n = sample == null ? 0 : Math.Min(sample.Length, SampleBytes);
                if (n > 0) Buffer.BlockCopy(sample, 0, input, 0, n);
                Stopwatch sw = Stopwatch.StartNew();
                string key = SampleCacheKey(m, input);
                lock (CacheLock)
                {
                    ContentPrediction cached;
                    if (PredictCache.TryGetValue(key, out cached))
                    {
                        ContentPrediction copy = cached.Clone();
                        copy.LatencyMs = sw.Elapsed.TotalMilliseconds;
                        return copy;
                    }
                }
                ContentPrediction p = PredictWithModel(input, m);
                lock (CacheLock)
                {
                    if (PredictCache.Count >= PredictCacheCapacity) PredictCache.Clear();
                    PredictCache[key] = p;
                }
                return p;
            }
            catch (Exception ex) { return NeutralPrediction(m, true, "inference-error: " + ex.Message); }
        }

        private static double Round4(double v) { return Math.Round(v, 4, MidpointRounding.AwayFromZero); }
        private static double Round6(double v) { return Math.Round(v, 6, MidpointRounding.AwayFromZero); }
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
