//    OpenFetch
//    Copyright (C) 2026 Saurabh Kumar Yadav
//
//    This program is free software: you can redistribute it and/or modify
//    it under the terms of the GNU General Public License as published by
//    the Free Software Foundation, either version 3 of the License, or
//    (at your option) any later version.
//
//    This program is distributed in the hope that it will be useful,
//    but WITHOUT ANY WARRANTY; without even the implied warranty of
//    MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
//    GNU General Public License for more details.
//
//    You should have received a copy of the GNU General Public License
//    along with this program.  If not, see <https://www.gnu.org/licenses/>.

// partner is the other side in tests of the Dart engine: a torrent client that isn't ours.
//
//	partner seed <dir>            makes a torrent of <dir> and offers it
//	partner get <dir> <magnet>    downloads into <dir>
//
// It prints one JSON object per line and runs until its input closes.
package main

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"flag"
	"fmt"
	"io"
	"net"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/anacrolix/dht/v2"
	peer_store "github.com/anacrolix/dht/v2/peer-store"
	"github.com/anacrolix/torrent"
	"github.com/anacrolix/torrent/bencode"
	"github.com/anacrolix/torrent/metainfo"
	"github.com/anacrolix/torrent/storage"
	"golang.org/x/time/rate"
)

func say(v map[string]any) {
	b, _ := json.Marshal(v)
	fmt.Println(string(b))
}

func must(err error) {
	if err != nil {
		say(map[string]any{"error": err.Error()})
		os.Exit(1)
	}
}

func main() {
	tcp := flag.Bool("tcp", true, "")
	utp := flag.Bool("utp", false, "")
	useDht := flag.Bool("dht", false, "")
	crypt := flag.String("crypt", "prefer", "prefer, require or off")
	up := flag.Int("up", 0, "bytes per second")
	piece := flag.Int64("piece", 256<<10, "")
	tracker := flag.String("tracker", "", "")
	listen := flag.String("listen", "127.0.0.1", "")
	nodes := flag.String("dhtnodes", "", "host:port,host:port to start the DHT from")
	flag.Parse()

	cfg := torrent.NewDefaultClientConfig()
	cfg.DataDir, cfg.Seed, cfg.NoDHT, cfg.NoDefaultPortForwarding, cfg.DisableIPv6 = flag.Arg(1), true, !*useDht, true, true
	cfg.ListenHost, cfg.ListenPort = func(string) string { return *listen }, 0
	cfg.DisableTCP, cfg.DisableUTP = !*tcp, !*utp
	switch *crypt {
	case "require":
		cfg.HeaderObfuscationPolicy = torrent.HeaderObfuscationPolicy{Preferred: true, RequirePreferred: true}
	case "off":
		cfg.HeaderObfuscationPolicy = torrent.HeaderObfuscationPolicy{RequirePreferred: true}
	}
	if *up > 0 {
		cfg.UploadRateLimiter = rate.NewLimiter(rate.Limit(*up), 64<<10)
	}
	cfg.DhtStartingNodes = func(string) dht.StartingNodesGetter {
		return func() (out []dht.Addr, err error) {
			for _, n := range strings.Split(*nodes, ",") {
				if a, err := net.ResolveUDPAddr("udp", n); err == nil && n != "" {
					out = append(out, dht.NewAddr(a))
				}
			}
			return
		}
	}
	cfg.ConfigureAnacrolixDhtServer = func(c *dht.ServerConfig) {
		c.NoSecurity, c.PeerStore = true, &peer_store.InMemory{}
	}
	cfg.DefaultStorage = storage.NewFileOpts(storage.NewFileClientOpts{ClientBaseDir: cfg.DataDir, PieceCompletion: storage.NewMapPieceCompletion()})
	cl, err := torrent.NewClient(cfg)
	must(err)
	defer cl.Close()

	switch flag.Arg(0) {
	case "seed":
		all, err := os.ReadDir(cfg.DataDir)
		must(err)
		info := metainfo.Info{PieceLength: *piece}
		must(info.BuildFromFilePath(filepath.Join(cfg.DataDir, all[0].Name())))
		mi := &metainfo.MetaInfo{Announce: *tracker}
		mi.InfoBytes, err = bencode.Marshal(info)
		must(err)
		t, err := cl.AddTorrent(mi)
		must(err)
		must(t.VerifyDataContext(context.Background()))
		var file bytes.Buffer
		must(mi.Write(&file))
		say(map[string]any{"port": cl.LocalPort(), "hash": mi.HashInfoBytes().HexString(), "torrent": base64.StdEncoding.EncodeToString(file.Bytes())})
	case "get":
		t, err := cl.AddMagnet(flag.Arg(2))
		must(err)
		say(map[string]any{"port": cl.LocalPort()})
		start := time.Now()
		go func() {
			<-t.GotInfo()
			t.DownloadAll()
			<-t.Complete().On()
			say(map[string]any{"done": true, "seconds": time.Since(start).Seconds()})
		}()
	}
	io.Copy(io.Discard, os.Stdin)
}
