import json
import unittest

import sync


class SyncTest(unittest.TestCase):
    def test_parse_cliproxy_api_key_prefers_newapi(self):
        cfg = """
host: ''
port: 8317
api-keys:
  - "first-key"
  - "newapi-secret-key" # inline comment
logging-to-file: true
"""
        self.assertEqual(sync.parse_cliproxy_api_key(cfg), "newapi-secret-key")

    def test_parse_cliproxy_api_key_fallback_first(self):
        cfg = "api-keys:\n  - only-key\n"
        self.assertEqual(sync.parse_cliproxy_api_key(cfg), "only-key")

    def test_group_upstream_models_merges_effort_and_keeps_tiered(self):
        upstream = [
            "claude-opus-5-5-low",
            "claude-opus-5-5-medium",
            "claude-opus-5-5-high",
            "gemini-helium-low",
            "gemini-helium-medium",
            "gemini-helium-high",
            "gemini-helium-xhigh",
            "gemini-helium-tiered-high",
            "gemini-helium-tiered-xhigh",
            "gpt-6-luna",
            "qwen4-35b-a3b",
        ]
        models, merged = sync.group_upstream_models(upstream, exclude_models={"qwen4-35b-a3b"})
        self.assertEqual(
            models,
            [
                "claude-opus-5-5",
                "gemini-helium",
                "gemini-helium-tiered-high",
                "gemini-helium-tiered-xhigh",
                "gpt-6-luna",
            ],
        )
        self.assertEqual(merged["claude-opus-5-5"], {"low", "medium", "high"})
        self.assertEqual(merged["gemini-helium"], {"low", "medium", "high", "xhigh"})

    def test_compute_channel_update_is_additive_and_idempotent(self):
        existing_csv = "custom-legacy-model,gemini-4-neon"
        existing_po = json.dumps({"operations": sync.build_effort_ops("gemini-4-neon", has_xhigh=True)})
        upstream = [
            "gemini-4-neon-low",
            "gemini-4-neon-medium",
            "gemini-4-neon-high",
            "gemini-4-neon-xhigh",
            "gemini-krypton-low",
            "gemini-krypton-medium",
            "gemini-krypton-high",
        ]

        models, ops, added, updated_bases = sync.compute_channel_update(
            existing_csv, existing_po, upstream
        )
        # Legacy model kept (additive-only), new merged model added
        self.assertEqual(models, ["custom-legacy-model", "gemini-4-neon", "gemini-krypton"])
        self.assertEqual(added, ["gemini-krypton"])
        self.assertEqual(updated_bases, ["gemini-krypton"])
        # No -xhigh upstream for krypton -> xhigh/max map to -high
        krypton_ops = [op for op in ops if sync._op_original_model(op) == "gemini-krypton"]
        self.assertEqual(len(krypton_ops), 5)
        self.assertEqual(krypton_ops[3]["value"], "gemini-krypton-high")
        self.assertEqual(krypton_ops[4]["value"], "gemini-krypton-high")

        # Second run with same state is a no-op
        models2, ops2, added2, updated_bases2 = sync.compute_channel_update(
            ",".join(models), json.dumps({"operations": ops}), upstream
        )
        self.assertEqual(added2, [])
        self.assertEqual(updated_bases2, [])
        self.assertEqual(models2, models)
        self.assertEqual(ops2, ops)


if __name__ == "__main__":
    unittest.main()
