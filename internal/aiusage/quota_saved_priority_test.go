package aiusage

import (
	"context"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// A key the user pasted into Rakko is an explicit choice: it must win
// over a key auto-found in another app's config, in both detection and
// fetching. Clearing the pasted key falls back to the local one (with
// the local config's own base URL where it carries one).

type captureRT struct {
	body string
	url  string
	auth string
}

func (c *captureRT) RoundTrip(req *http.Request) (*http.Response, error) {
	c.url = req.URL.String()
	c.auth = req.Header.Get("Authorization")
	return &http.Response{
		StatusCode: http.StatusOK,
		Header:     http.Header{"Content-Type": {"application/json"}},
		Body:       io.NopCloser(strings.NewReader(c.body)),
		Request:    req,
	}, nil
}

func writeClaudeSettings(t *testing.T, home, token, base string) {
	t.Helper()
	dir := filepath.Join(home, ".claude")
	if err := os.MkdirAll(dir, 0o755); err != nil {
		t.Fatal(err)
	}
	doc := `{"env":{"ANTHROPIC_AUTH_TOKEN":"` + token + `","ANTHROPIC_BASE_URL":"` + base + `"}}`
	if err := os.WriteFile(filepath.Join(dir, "settings.json"), []byte(doc), 0o600); err != nil {
		t.Fatal(err)
	}
}

func writeLocalConfig(t *testing.T, home string, name, doc string) {
	t.Helper()
	dir := filepath.Join(home, filepath.Dir(name))
	if err := os.MkdirAll(dir, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(home, name), []byte(doc), 0o600); err != nil {
		t.Fatal(err)
	}
}

func TestSavedKeyBeatsLocalKey(t *testing.T) {
	// Keep opencode's XDG fallback inside the temp home so a developer
	// machine's real auth.json can never leak into a subtest.
	t.Setenv("XDG_DATA_HOME", filepath.Join(t.TempDir(), "xdg-empty"))

	cases := []struct {
		name      string
		tool      Tool
		writeLoc  func(t *testing.T, home string)
		fetch     func(ctx context.Context, env Env) Quota
		body      string
		savedAuth string
		localAuth string
		savedURL  string
		localURL  string
		setURL    func(env *Env, url string)
	}{
		{
			name: "GLM",
			tool: ToolGLM,
			writeLoc: func(t *testing.T, home string) {
				// z.ai local base differs from the saved-key default
				// (open.bigmodel.cn), so the URL proves which key won.
				writeClaudeSettings(t, home, "glm-local", "https://api.z.ai/api/anthropic")
			},
			fetch:     FetchGLM,
			body:      `{"success":true,"data":{"level":"pro","limits":[{"type":"TOKENS_LIMIT","unit":3,"number":5,"percentage":12,"nextResetTime":1795096800000}]}}`,
			savedAuth: "glm-saved",
			localAuth: "glm-local",
			savedURL:  "https://open.bigmodel.cn/api/monitor/usage/quota/limit",
			localURL:  "https://api.z.ai/api/monitor/usage/quota/limit",
			setURL:    func(env *Env, url string) { env.GLMBaseURL = url },
		},
		{
			name: "Kimi",
			tool: ToolKimi,
			writeLoc: func(t *testing.T, home string) {
				writeClaudeSettings(t, home, "kimi-local", "https://api.kimi.ai/coding/v1")
			},
			fetch:     FetchKimi,
			body:      `{"limits":[{"window":{"duration":300,"timeUnit":"TIME_UNIT_MINUTE"},"detail":{"limit":"100","remaining":"88","resetTime":"2026-11-19T17:00:00Z"}}]}`,
			savedAuth: "Bearer kimi-saved",
			localAuth: "Bearer kimi-local",
			savedURL:  "https://api.kimi.com/coding/v1/usages",
			localURL:  "https://api.kimi.ai/coding/v1/usages",
			setURL:    func(env *Env, url string) { env.KimiBaseURL = url },
		},
		{
			name: "OpenCodeGo",
			tool: ToolOpencode,
			writeLoc: func(t *testing.T, home string) {
				writeLocalConfig(t, home, ".local/share/opencode/auth.json", `{"opencode-go":{"type":"api","key":"oc-local"}}`)
			},
			fetch:     FetchOpenCodeGo,
			body:      `{"usage":{"rolling":{"status":"ok","percent":37,"resetsAt":"2026-11-19T16:00:00Z"}}}`,
			savedAuth: "Bearer oc-saved",
			localAuth: "Bearer oc-local",
			savedURL:  "https://opencode.ai/zen/go/v1/usage",
			localURL:  "https://opencode.ai/zen/go/v1/usage",
			setURL:    func(env *Env, url string) { env.OpenCodeGoURL = url },
		},
		{
			name: "CommandCode",
			tool: ToolCommandCode,
			writeLoc: func(t *testing.T, home string) {
				writeLocalConfig(t, home, ".commandcode/auth.json", `{"apiKey":"cc-local"}`)
			},
			fetch:     FetchCommandCode,
			body:      `{"credits":{"planId":"individual-pro"},"windowLimits":{"fiveHour":{"used":3,"cap":10,"resetAt":1795096800000}}}`,
			savedAuth: "Bearer cc-saved",
			localAuth: "Bearer cc-local",
			savedURL:  "https://api.commandcode.ai/alpha/billing/credits",
			localURL:  "https://api.commandcode.ai/alpha/billing/credits",
			setURL:    func(env *Env, url string) { env.CommandCodeBaseURL = url },
		},
		{
			name: "DeepSeek",
			tool: ToolDeepSeek,
			writeLoc: func(t *testing.T, home string) {
				writeClaudeSettings(t, home, "ds-local", "https://api.deepseek.com/anthropic")
			},
			fetch:     FetchDeepSeek,
			body:      `{"is_available":true,"balance_infos":[{"currency":"CNY","total_balance":"86.40"}]}`,
			savedAuth: "Bearer ds-saved",
			localAuth: "Bearer ds-local",
			savedURL:  "https://api.deepseek.com/user/balance",
			localURL:  "https://api.deepseek.com/user/balance",
			setURL:    func(env *Env, url string) { env.DeepSeekBaseURL = url },
		},
	}

	savedSecret := func(tcTool Tool, key string) func(Tool) string {
		return func(tool Tool) string {
			if tool == tcTool {
				return key
			}
			return ""
		}
	}
	savedKeys := map[Tool]string{
		ToolGLM: "glm-saved", ToolKimi: "kimi-saved", ToolOpencode: "oc-saved",
		ToolCommandCode: "cc-saved", ToolDeepSeek: "ds-saved",
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			ctx := context.Background()

			// Detection: saved + local -> saved; local only -> local;
			// saved only -> saved; neither -> none.
			homeBoth := t.TempDir()
			tc.writeLoc(t, homeBoth)
			envBoth := testEnv(homeBoth)
			envBoth.Secrets = savedSecret(tc.tool, savedKeys[tc.tool])
			if got := DetectQuotaSource(tc.tool, envBoth); got.Kind != SourceSavedKey {
				t.Fatalf("both keys: Detect = %v, want SourceSavedKey", got.Kind)
			}
			envLocal := testEnv(homeBoth)
			if got := DetectQuotaSource(tc.tool, envLocal); got.Kind != SourceLocalKey {
				t.Fatalf("local only: Detect = %v, want SourceLocalKey", got.Kind)
			}
			envSavedOnly := testEnv(t.TempDir())
			envSavedOnly.Secrets = savedSecret(tc.tool, savedKeys[tc.tool])
			if got := DetectQuotaSource(tc.tool, envSavedOnly); got.Kind != SourceSavedKey {
				t.Fatalf("saved only: Detect = %v, want SourceSavedKey", got.Kind)
			}
			if got := DetectQuotaSource(tc.tool, testEnv(t.TempDir())); got.Kind != SourceNone {
				t.Fatalf("no keys: Detect = %v, want SourceNone", got.Kind)
			}

			// Fetcher with both keys: request must carry the saved key.
			// httptest + base-URL override, as in the other fetcher tests.
			var gotAuth string
			srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				gotAuth = r.Header.Get("Authorization")
				_, _ = w.Write([]byte(tc.body))
			}))
			defer srv.Close()
			envFetch := testEnv(homeBoth)
			envFetch.Secrets = savedSecret(tc.tool, savedKeys[tc.tool])
			tc.setURL(&envFetch, srv.URL)
			if q := tc.fetch(ctx, envFetch); q.Status != QuotaOK {
				t.Fatalf("both keys fetch = %+v, want QuotaOK", q)
			}
			if gotAuth != tc.savedAuth {
				t.Fatalf("both keys Authorization = %q, want %q (saved wins)", gotAuth, tc.savedAuth)
			}

			// Fetcher with local only: local key and local base URL.
			// A capturing transport sees the real URL; an override
			// would mask which base URL the code picked.
			rt := &captureRT{body: tc.body}
			envRT := testEnv(homeBoth)
			envRT.HTTP = &http.Client{Transport: rt}
			if q := tc.fetch(ctx, envRT); q.Status != QuotaOK {
				t.Fatalf("local only fetch = %+v, want QuotaOK", q)
			}
			if rt.auth != tc.localAuth {
				t.Fatalf("local only Authorization = %q, want %q", rt.auth, tc.localAuth)
			}
			if rt.url != tc.localURL {
				t.Fatalf("local only URL = %q, want %q", rt.url, tc.localURL)
			}

			// Fetcher with saved only: saved key, default base URL.
			rt2 := &captureRT{body: tc.body}
			envRT2 := testEnv(t.TempDir())
			envRT2.Secrets = savedSecret(tc.tool, savedKeys[tc.tool])
			envRT2.HTTP = &http.Client{Transport: rt2}
			if q := tc.fetch(ctx, envRT2); q.Status != QuotaOK {
				t.Fatalf("saved only fetch = %+v, want QuotaOK", q)
			}
			if rt2.auth != tc.savedAuth {
				t.Fatalf("saved only Authorization = %q, want %q", rt2.auth, tc.savedAuth)
			}
			if rt2.url != tc.savedURL {
				t.Fatalf("saved only URL = %q, want %q", rt2.url, tc.savedURL)
			}
		})
	}
}
