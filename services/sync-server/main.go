// Command veyora-server is the personal-instance sync service.
//
// It is intentionally a single binary with no external services: SQLite on disk,
// personal instance tokens, one HTTP listener. Deploy it, back up the data
// directory, done.
package main

import (
	"context"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"log/slog"
	"net/http"
	"os"
	"os/signal"
	"strings"
	"syscall"
	"text/tabwriter"
	"time"

	"github.com/sseaan/Veyora/internal/domain"
	"github.com/sseaan/Veyora/services/sync-server/internal/api"
	"github.com/sseaan/Veyora/services/sync-server/internal/config"
	"github.com/sseaan/Veyora/services/sync-server/internal/store"
)

// Version is the server build version.
const Version = "1.0.0"

func main() {
	if err := run(os.Args[1:]); err != nil {
		fmt.Fprintln(os.Stderr, "veyora-server:", err)
		os.Exit(1)
	}
}

func run(args []string) error {
	// Accept -data-dir / -listen before or after the subcommand. Users type
	// both forms, and failing on flag position is a pointless papercut.
	args, dataDirOverride, listenOverride := extractGlobalFlags(args)
	global := flag.NewFlagSet("veyora-server", flag.ContinueOnError)
	global.SetOutput(os.Stderr)
	dataDirFlag := global.String("data-dir", "", "data directory (default $VEYORA_DATA_DIR or ./data)")
	listenFlag := global.String("listen", "", "listen address (default $VEYORA_LISTEN or 127.0.0.1:8787)")
	global.Usage = func() { usage(global) }
	if err := global.Parse(args); err != nil {
		return err
	}
	rest := global.Args()
	if len(rest) == 0 {
		usage(global)
		return errors.New("a command is required")
	}
	command := rest[0]
	commandArgs := rest[1:]

	cfg, err := config.FromEnv()
	if err != nil {
		return err
	}
	if *dataDirFlag != "" {
		cfg.DataDir = *dataDirFlag
	}
	if *listenFlag != "" {
		cfg.Listen = *listenFlag
	}
	if dataDirOverride != "" {
		cfg.DataDir = dataDirOverride
	}
	if listenOverride != "" {
		cfg.Listen = listenOverride
	}

	switch command {
	case "init":
		return cmdInit(cfg)
	case "serve":
		return cmdServe(cfg, commandArgs)
	case "token":
		return cmdToken(cfg, commandArgs)
	case "device":
		return cmdDevice(cfg, commandArgs)
	case "status":
		return cmdStatus(cfg)
	case "version":
		fmt.Println("veyora-server", Version, "schema", domain.SchemaVersion)
		return nil
	case "help", "-h", "--help":
		usage(global)
		return nil
	default:
		usage(global)
		return fmt.Errorf("unknown command %q", command)
	}
}

// extractGlobalFlags removes -data-dir and -listen wherever they appear and
// returns the remaining arguments.
func extractGlobalFlags(args []string) (rest []string, dataDir, listen string) {
	rest = make([]string, 0, len(args))
	for i := 0; i < len(args); i++ {
		arg := args[i]
		assign := func(name string, target *string) bool {
			if arg == name && i+1 < len(args) {
				*target = args[i+1]
				i++
				return true
			}
			if strings.HasPrefix(arg, name+"=") {
				*target = strings.TrimPrefix(arg, name+"=")
				return true
			}
			return false
		}
		switch {
		case arg == "-data-dir" || arg == "--data-dir":
			assign("-data-dir", &dataDir)
		case strings.HasPrefix(arg, "-data-dir=") || strings.HasPrefix(arg, "--data-dir="):
			value := strings.SplitN(arg, "=", 2)[1]
			dataDir = value
		case arg == "-listen" || arg == "--listen":
			assign("-listen", &listen)
		case strings.HasPrefix(arg, "-listen=") || strings.HasPrefix(arg, "--listen="):
			value := strings.SplitN(arg, "=", 2)[1]
			listen = value
		default:
			rest = append(rest, arg)
		}
	}
	return rest, dataDir, listen
}

func usage(fs *flag.FlagSet) {
	fmt.Fprintf(fs.Output(), `veyora-server %s - personal Veyora sync service

Usage:
  veyora-server [global flags] <command> [command flags]

Commands:
  init                     create the data directory, migrate the database and
                           create the first token when none exists
  serve                    run the HTTP sync service
  token create [-label S]  create a personal instance token (printed once)
  token list               list token labels, prefixes and state
  token revoke -hash H     revoke a token by its full SHA-256 hash
  device list              list registered devices
  device revoke -id UUID   revoke a device
  status                   print sync status as JSON
  version                  print the build version

Environment:
  VEYORA_LISTEN              listen address (default 127.0.0.1:8787)
  VEYORA_DATA_DIR            data directory (default ./data)
  VEYORA_TOKEN_HASH          bootstrap token SHA-256 hash, comma separated
  VEYORA_TLS_CERT            TLS certificate path
  VEYORA_TLS_KEY             TLS private key path
  VEYORA_ALLOW_INSECURE_HTTP set to 1 to allow plain HTTP on a non-loopback bind
  VEYORA_MAX_BATCH           max operations per push (default 1000)
  VEYORA_MAX_PULL            max operations per pull (default 5000)

Global flags:
`, Version)
	fs.PrintDefaults()
}

func openStore(cfg config.Config) (*store.Store, error) {
	if err := os.MkdirAll(cfg.DataDir, 0o700); err != nil {
		return nil, fmt.Errorf("create data directory: %w", err)
	}
	st, err := store.Open(context.Background(), cfg.DatabasePath())
	if err != nil {
		return nil, err
	}
	version, err := st.SchemaVersion(context.Background())
	if err != nil {
		st.Close()
		return nil, err
	}
	if version != domain.SchemaVersion {
		st.Close()
		return nil, fmt.Errorf("database schema version %d does not match the supported version %d", version, domain.SchemaVersion)
	}
	return st, nil
}

func cmdInit(cfg config.Config) error {
	st, err := openStore(cfg)
	if err != nil {
		return err
	}
	defer st.Close()

	fmt.Println("data directory:", cfg.DataDir)
	fmt.Println("database:      ", cfg.DatabasePath())
	fmt.Println("schema version:", domain.SchemaVersion)

	count, err := st.TokenCount(context.Background())
	if err != nil {
		return err
	}
	if count == 0 && len(cfg.TokenHashes) == 0 {
		token, hash, err := st.CreateToken(context.Background(), "initial")
		if err != nil {
			return err
		}
		fmt.Println()
		fmt.Println("Created the first personal instance token. It is shown ONCE:")
		fmt.Println()
		fmt.Println("  " + token)
		fmt.Println()
		fmt.Println("Store it in the client's Keychain / secure storage. Server-side hash:")
		fmt.Println("  " + hash)
	} else {
		fmt.Println("tokens:", count, "configured hashes:", len(cfg.TokenHashes))
	}
	fmt.Println()
	fmt.Println("Next: veyora-server serve")
	return nil
}

func cmdServe(cfg config.Config, args []string) error {
	fs := flag.NewFlagSet("serve", flag.ContinueOnError)
	fs.SetOutput(os.Stderr)
	if err := fs.Parse(args); err != nil {
		return err
	}
	if err := cfg.Validate(); err != nil {
		return err
	}

	logger := slog.New(slog.NewJSONHandler(os.Stderr, &slog.HandlerOptions{Level: slog.LevelInfo}))
	slog.SetDefault(logger)

	st, err := openStore(cfg)
	if err != nil {
		return err
	}
	defer st.Close()

	handler := api.New(st, cfg, logger)
	server := &http.Server{
		Addr:              cfg.Listen,
		Handler:           handler.Handler(),
		ReadHeaderTimeout: cfg.ReadHeaderTimeout,
		WriteTimeout:      cfg.WriteTimeout,
		IdleTimeout:       cfg.IdleTimeout,
	}

	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()

	errCh := make(chan error, 1)
	go func() {
		logger.Info("listening",
			"addr", cfg.Listen,
			"tls", cfg.TLSEnabled(),
			"dataDir", cfg.DataDir,
			"maxBatch", cfg.MaxBatch,
			"maxPull", cfg.MaxPull,
			"version", Version,
		)
		if cfg.TLSEnabled() {
			errCh <- server.ListenAndServeTLS(cfg.TLSCert, cfg.TLSKey)
			return
		}
		if !cfg.AllowInsecureHTTP && !strings.HasPrefix(cfg.Listen, "127.") && !strings.HasPrefix(cfg.Listen, "[::1]") && !strings.HasPrefix(cfg.Listen, "localhost") {
			logger.Warn("serving plain HTTP on a non-loopback address", "addr", cfg.Listen)
		}
		errCh <- server.ListenAndServe()
	}()

	select {
	case err := <-errCh:
		if errors.Is(err, http.ErrServerClosed) {
			return nil
		}
		return err
	case <-ctx.Done():
		logger.Info("shutting down")
		shutdownCtx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
		defer cancel()
		if err := server.Shutdown(shutdownCtx); err != nil {
			return fmt.Errorf("shutdown: %w", err)
		}
		return nil
	}
}

func cmdToken(cfg config.Config, args []string) error {
	if len(args) == 0 {
		return errors.New("usage: veyora-server token create|list|revoke")
	}
	switch args[0] {
	case "create":
		fs := flag.NewFlagSet("token create", flag.ContinueOnError)
		label := fs.String("label", "client", "human readable label for the token")
		if err := fs.Parse(args[1:]); err != nil {
			return err
		}
		st, err := openStore(cfg)
		if err != nil {
			return err
		}
		defer st.Close()
		token, hash, err := st.CreateToken(context.Background(), *label)
		if err != nil {
			return err
		}
		fmt.Println("token (shown once, store it in the client securely):")
		fmt.Println("  " + token)
		fmt.Println("sha256 (server-side only):")
		fmt.Println("  " + hash)
		return nil
	case "list":
		st, err := openStore(cfg)
		if err != nil {
			return err
		}
		defer st.Close()
		tokens, err := st.ListTokens(context.Background())
		if err != nil {
			return err
		}
		w := tabwriter.NewWriter(os.Stdout, 0, 0, 2, ' ', 0)
		fmt.Fprintln(w, "HASH\tLABEL\tCREATED\tLAST USED\tSTATE")
		for _, t := range tokens {
			state := "active"
			if t.RevokedAt != nil {
				state = "revoked"
			}
			lastUsed := "-"
			if t.LastUsedAt != nil {
				lastUsed = t.LastUsedAt.Format(time.RFC3339)
			}
			fmt.Fprintf(w, "%s…\t%s\t%s\t%s\t%s\n", t.HashPrefix, t.Label, t.CreatedAt.Format(time.RFC3339), lastUsed, state)
		}
		return w.Flush()
	case "revoke":
		fs := flag.NewFlagSet("token revoke", flag.ContinueOnError)
		hash := fs.String("hash", "", "full SHA-256 hash of the token")
		if err := fs.Parse(args[1:]); err != nil {
			return err
		}
		if *hash == "" {
			return errors.New("token revoke requires -hash")
		}
		st, err := openStore(cfg)
		if err != nil {
			return err
		}
		defer st.Close()
		if err := st.RevokeToken(context.Background(), strings.ToLower(strings.TrimSpace(*hash))); err != nil {
			return err
		}
		fmt.Println("token revoked")
		return nil
	default:
		return fmt.Errorf("unknown token command %q", args[0])
	}
}

func cmdDevice(cfg config.Config, args []string) error {
	if len(args) == 0 {
		return errors.New("usage: veyora-server device list|revoke")
	}
	st, err := openStore(cfg)
	if err != nil {
		return err
	}
	defer st.Close()
	switch args[0] {
	case "list":
		devices, err := st.DeviceRecords(context.Background())
		if err != nil {
			return err
		}
		w := tabwriter.NewWriter(os.Stdout, 0, 0, 2, ' ', 0)
		fmt.Fprintln(w, "DEVICE ID\tNAME\tPLATFORM\tLAST SEEN\tSTATE")
		for _, d := range devices {
			state := "active"
			if d.RevokedAt != nil {
				state = "revoked"
			}
			fmt.Fprintf(w, "%s\t%s\t%s\t%s\t%s\n", d.DeviceID, d.DisplayName, d.Platform, d.LastSeenAt.Format(time.RFC3339), state)
		}
		return w.Flush()
	case "revoke":
		fs := flag.NewFlagSet("device revoke", flag.ContinueOnError)
		id := fs.String("id", "", "device UUID")
		if err := fs.Parse(args[1:]); err != nil {
			return err
		}
		if *id == "" {
			return errors.New("device revoke requires -id")
		}
		if err := st.RevokeDevice(context.Background(), domain.DeviceID(*id)); err != nil {
			return err
		}
		fmt.Println("device revoked")
		return nil
	default:
		return fmt.Errorf("unknown device command %q", args[0])
	}
}

func cmdStatus(cfg config.Config) error {
	st, err := openStore(cfg)
	if err != nil {
		return err
	}
	defer st.Close()
	status, err := st.Status(context.Background())
	if err != nil {
		return err
	}
	enc := json.NewEncoder(os.Stdout)
	enc.SetIndent("", "  ")
	return enc.Encode(status)
}
