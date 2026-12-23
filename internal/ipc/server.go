package ipc

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"log/slog"
	"net"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/stigoleg/keep-alive/v2/internal/cli/output"
	"github.com/stigoleg/keep-alive/v2/internal/session"
)

// Server is the listening side. Listen takes the single-instance lock, Serve
// answers requests, Close gives everything back.
type Server struct {
	info     ServerInfo
	dir      string
	sockPath string

	mu        sync.Mutex
	lock      *os.File
	ln        net.Listener      // replaced by repair
	conns     map[net.Conn]bool // true while it streams events
	closing   bool              // shutdown started; no new connections are tracked
	serving   bool              // Serve was called
	released  bool              // Close finished
	done      chan struct{}     // closed by shutdown
	serveDone chan struct{}     // closed when Serve returns
	handlers  sync.WaitGroup
	closeErr  error
}

// Listen takes the lock and starts listening. Another live instance yields an
// error matching ErrAlreadyRunning; a socket left behind by a dead instance is
// removed.
func Listen(info ServerInfo) (*Server, error) {
	if info.PID == 0 {
		info.PID = os.Getpid()
	}
	if info.Origin == "" {
		info.Origin = OriginTerminal
	}
	dir, err := Dir()
	if err != nil {
		return nil, err
	}
	if err := ensureDir(dir); err != nil {
		return nil, err
	}
	lockPath := filepath.Join(dir, LockName)
	lock, err := acquireLock(lockPath)
	if errors.Is(err, errLocked) {
		return nil, &AlreadyRunningError{PID: readPID(lockPath)}
	}
	if err != nil {
		return nil, fmt.Errorf("ipc: lock %s: %w", lockPath, err)
	}
	if err := writePID(lock, info.PID); err != nil {
		releaseLock(lock)
		return nil, fmt.Errorf("ipc: lock %s: %w", lockPath, err)
	}
	sock := filepath.Join(dir, SocketName)
	ln, err := listenSocket(sock)
	if err != nil {
		releaseLock(lock)
		return nil, err
	}
	return &Server{
		info:      info,
		dir:       dir,
		sockPath:  sock,
		lock:      lock,
		ln:        ln,
		conns:     map[net.Conn]bool{},
		done:      make(chan struct{}),
		serveDone: make(chan struct{}),
	}, nil
}

// listenSocket creates the socket. The caller holds the lock, so a file in
// its place is stale.
func listenSocket(sock string) (net.Listener, error) {
	if err := os.Remove(sock); err != nil && !errors.Is(err, fs.ErrNotExist) {
		return nil, fmt.Errorf("ipc: remove stale socket: %w", err)
	}
	ln, err := net.Listen("unix", sock)
	if err != nil {
		return nil, fmt.Errorf("ipc: %w", err)
	}
	// Closing would remove whatever has the path by then, also the socket
	// of another instance; Close does it instead.
	ln.(*net.UnixListener).SetUnlinkOnClose(false)
	if err := restrictSocket(sock); err != nil {
		ln.Close()
		_ = os.Remove(sock)
		return nil, fmt.Errorf("ipc: %w", err)
	}
	return ln, nil
}

func writePID(f *os.File, pid int) error {
	if err := f.Truncate(0); err != nil {
		return err
	}
	_, err := f.WriteAt([]byte(strconv.Itoa(pid)+"\n"), 0)
	return err
}

// readPID reads the holder's pid, waiting briefly for a holder that has just
// taken the lock and not written its pid yet.
func readPID(path string) int {
	for range 10 {
		b, err := os.ReadFile(path)
		if err == nil {
			if pid, err := strconv.Atoi(strings.TrimSpace(string(b))); err == nil {
				return pid
			}
		}
		time.Sleep(20 * time.Millisecond)
	}
	return 0
}

// Serve answers requests until ctx is cancelled or Close is called; it
// returns nil then, after every connection has finished.
func (s *Server) Serve(ctx context.Context, c Controller) error {
	s.mu.Lock()
	if s.serving {
		s.mu.Unlock()
		return errors.New("ipc: Serve called twice")
	}
	s.serving = true
	s.mu.Unlock()
	defer close(s.serveDone)
	defer context.AfterFunc(ctx, s.shutdown)()
	repairing := make(chan struct{})
	go func() {
		defer close(repairing)
		s.watchFiles()
	}()

	backoff := time.Duration(0)
	for {
		ln := s.listener()
		conn, err := ln.Accept()
		if err != nil {
			if s.isClosing() {
				s.handlers.Wait()
				<-repairing
				return nil
			}
			if s.listener() != ln {
				continue // repair replaced it
			}
			// Out of file descriptors, or a client that gave up: without
			// the socket nobody could stop this instance, so keep going.
			if backoff == 0 {
				slog.Warn("ipc: accept failed; trying again", "err", err)
			}
			backoff = min(max(2*backoff, 5*time.Millisecond), time.Second)
			select {
			case <-s.done:
			case <-time.After(backoff):
			}
			continue
		}
		backoff = 0
		if !s.track(conn) {
			conn.Close()
			continue
		}
		go func() {
			defer s.handlers.Done()
			defer s.untrack(conn)
			s.handle(conn, c)
		}()
	}
}

// repairInterval is how often the server looks whether its files are still
// there; a variable so tests can shorten it.
var repairInterval = 30 * time.Second

// watchFiles puts the socket and the lock file back when something deleted
// them (a cache cleaner, say): without them no other keepalive could find
// this one, and a second one would start next to it.
func (s *Server) watchFiles() {
	t := time.NewTicker(repairInterval)
	defer t.Stop()
	failing := false
	for {
		select {
		case <-s.done:
			return
		case <-t.C:
		}
		err := s.repair()
		if err != nil && !failing {
			slog.Warn("ipc: cannot restore the control socket; trying again", "err", err)
		}
		failing = err != nil
	}
}

// repair recreates a missing lock file and socket. When another instance has
// taken the lock file's place in the meantime, it owns both and nothing is
// changed.
func (s *Server) repair() error {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.closing {
		return nil
	}
	lockPath := filepath.Join(s.dir, LockName)
	if !sameFile(lockPath, s.lock) {
		if err := ensureDir(s.dir); err != nil {
			return err
		}
		lock, err := acquireLock(lockPath)
		if err != nil {
			return fmt.Errorf("ipc: lock %s: %w", lockPath, err)
		}
		if err := writePID(lock, s.info.PID); err != nil {
			releaseLock(lock)
			return fmt.Errorf("ipc: lock %s: %w", lockPath, err)
		}
		_ = releaseLock(s.lock)
		s.lock = lock
		slog.Info("ipc: the lock file was deleted; created it again")
	}
	if _, err := os.Lstat(s.sockPath); !errors.Is(err, fs.ErrNotExist) {
		return nil
	}
	ln, err := listenSocket(s.sockPath)
	if err != nil {
		return err
	}
	old := s.ln
	s.ln = ln
	old.Close() // wakes Serve, which goes on with the new one
	slog.Info("ipc: the control socket was deleted; created it again")
	return nil
}

// sameFile reports whether path still is the open file f.
func sameFile(path string, f *os.File) bool {
	onDisk, err := os.Stat(path)
	if err != nil {
		return false
	}
	open, err := f.Stat()
	return err != nil || os.SameFile(onDisk, open)
}

func (s *Server) listener() net.Listener {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.ln
}

// Close stops serving, closes every connection (ending subscriptions),
// removes the socket and releases the lock. It is safe to call more than once.
func (s *Server) Close() error {
	s.shutdown()
	s.mu.Lock()
	serving := s.serving
	s.mu.Unlock()
	if serving {
		<-s.serveDone
	}
	s.handlers.Wait()

	s.mu.Lock()
	defer s.mu.Unlock()
	if s.released {
		return s.closeErr
	}
	s.released = true
	var errs []error
	// The socket is another instance's when that one has the lock file.
	if sameFile(filepath.Join(s.dir, LockName), s.lock) {
		if err := os.Remove(s.sockPath); err != nil && !errors.Is(err, fs.ErrNotExist) {
			errs = append(errs, err)
		}
	}
	if err := releaseLock(s.lock); err != nil {
		errs = append(errs, err)
	}
	if err := errors.Join(errs...); err != nil {
		s.closeErr = fmt.Errorf("ipc: close: %w", err)
	}
	return s.closeErr
}

func (s *Server) shutdown() {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.closing {
		return
	}
	s.closing = true
	close(s.done)
	s.ln.Close()
	for conn, streams := range s.conns {
		if streams { // it ends itself, after the last events
			conn.SetWriteDeadline(time.Now().Add(drainTimeout))
		} else {
			conn.Close()
		}
	}
}

func (s *Server) isClosing() bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.closing
}

func (s *Server) track(conn net.Conn) bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.closing {
		return false
	}
	s.conns[conn] = false
	s.handlers.Add(1)
	return true
}

// streams keeps shutdown from closing conn before its last events are out;
// false when the shutdown came first.
func (s *Server) streams(conn net.Conn) bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.closing {
		return false
	}
	s.conns[conn] = true
	return true
}

// allowWrite sets how long the next write to a streaming conn may take: less
// once the server closes. shutdown does the same for a write that has begun.
func (s *Server) allowWrite(conn net.Conn) {
	s.mu.Lock()
	defer s.mu.Unlock()
	d := writeTimeout
	if s.closing {
		d = drainTimeout
	}
	conn.SetWriteDeadline(time.Now().Add(d))
}

func (s *Server) untrack(conn net.Conn) {
	s.mu.Lock()
	defer s.mu.Unlock()
	delete(s.conns, conn)
}

var (
	errEmpty    = errors.New("connection closed without a request")
	errTooLarge = errors.New("too large")
)

// readLine reads one newline-terminated line of at most limit bytes. A final
// line without a newline is accepted when the peer closes after it.
func readLine(br *bufio.Reader, limit int) ([]byte, error) {
	var line []byte
	for {
		chunk, err := br.ReadSlice('\n')
		line = append(line, chunk...)
		if len(line) > limit+1 || (len(line) == limit+1 && line[limit] != '\n') {
			return nil, errTooLarge
		}
		switch {
		case err == nil:
			return line, nil
		case errors.Is(err, bufio.ErrBufferFull):
			continue
		case errors.Is(err, io.EOF) && len(line) > 0:
			return line, nil
		case errors.Is(err, io.EOF):
			return nil, errEmpty
		default:
			return nil, err
		}
	}
}

func (s *Server) handle(conn net.Conn, c Controller) {
	defer conn.Close()
	conn.SetReadDeadline(time.Now().Add(requestTimeout))
	br := bufio.NewReader(conn)
	line, err := readLine(br, MaxRequestSize)
	switch {
	case err == nil:
	case errors.Is(err, errEmpty):
		return // a probe from Dial
	case errors.Is(err, errTooLarge):
		s.reply(conn, failure("request too large (max %d bytes)", MaxRequestSize))
		return
	case isTimeout(err):
		s.reply(conn, failure("request timed out after %s", requestTimeout))
		return
	default:
		slog.Debug("ipc: read request", "err", err)
		return
	}
	req, err := decodeRequest(line)
	if err != nil {
		s.reply(conn, failure("%v", err))
		return
	}
	switch req.Cmd {
	case cmdStatus:
		snap := output.NewJSONSnapshot(c.Snapshot())
		resp := success()
		resp.PID, resp.Version, resp.Origin, resp.Snapshot = s.info.PID, s.info.Version, s.info.Origin, &snap
		s.reply(conn, resp)
	case cmdStop:
		s.reply(conn, success()) // first: stopping closes this connection
		c.Stop(session.ReasonIPC)
	case cmdSetActive:
		c.SetActive(*req.Active)
		s.reply(conn, success())
	case cmdExtend, cmdSetEnd:
		if s.info.Origin == OriginService {
			// It would end until the next login; nobody means that.
			s.reply(conn, failure("the login service has no end time; pause it instead"))
			return
		}
		if req.Cmd == cmdExtend {
			c.Extend(time.Duration(*req.Seconds) * time.Second)
		} else {
			c.SetEnd(*req.Until)
		}
		s.reply(conn, success())
	case cmdPause:
		var d time.Duration
		if req.Seconds != nil {
			d = time.Duration(*req.Seconds) * time.Second
		}
		c.Pause(d)
		s.reply(conn, success())
	case cmdResume:
		c.Resume()
		s.reply(conn, success())
	case cmdSubscribe:
		s.stream(conn, c)
	}
}

func (s *Server) reply(conn net.Conn, resp response) error {
	conn.SetWriteDeadline(time.Now().Add(writeTimeout))
	return encoder(conn).Encode(resp)
}

func encoder(w io.Writer) *json.Encoder {
	enc := json.NewEncoder(w)
	enc.SetEscapeHTML(false)
	return enc
}

// stream forwards session events until the session ends, the client goes
// away or the server shuts down.
func (s *Server) stream(conn net.Conn, c Controller) {
	events, cancel := c.Subscribe()
	defer cancel()
	conn.SetReadDeadline(time.Time{})
	// Marked before the reply: a client that has it gets the last events.
	if !s.streams(conn) || s.reply(conn, success()) != nil {
		return
	}
	gone := make(chan struct{})
	go func() {
		io.Copy(io.Discard, conn) // returns when the client closes or conn is closed
		close(gone)
	}()
	defer func() {
		conn.Close()
		<-gone
	}()
	enc := encoder(conn)
	send := func(ev session.Event) error {
		return enc.Encode(wireEvent{V: ProtocolVersion, JSONEvent: output.NewJSONEvent(ev)})
	}
	for {
		select {
		case ev, ok := <-events:
			if !ok {
				return
			}
			s.allowWrite(conn)
			if send(ev) != nil {
				return
			}
		case <-gone:
			return
		case <-s.done:
			// The server closes as soon as the session has ended; what is
			// still waiting says how it ended.
			s.allowWrite(conn)
			for {
				select {
				case ev, ok := <-events:
					if !ok || send(ev) != nil {
						return
					}
				default:
					return
				}
			}
		}
	}
}

func isTimeout(err error) bool {
	var ne net.Error
	return errors.As(err, &ne) && ne.Timeout()
}
