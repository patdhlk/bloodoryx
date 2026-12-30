# bloodoryx

Shared-memory messaging between processes, zero-copy if you want it, written in [Blood](https://github.com/anomalyco/blood). It reimplements the ideas of [iceoryx2](https://github.com/eclipse-iceoryx/iceoryx2). It isn't a binding: there is no C, no FFI and no `std.Unsafe`.

**Status: prototype.** It can't talk to iceoryx2 processes, because its shared memory layout is its own. Tested with Blood 0.0.28 on Linux x86-64 and macOS arm64.

| Service | Ports | For |
|---|---|---|
| `Topic` | `Publisher`, `Subscriber` | Sending samples to every subscriber, with optional history |
| `EventService` | `Notifier`, `Listener` | Waking others up, without data |
| `Rpc` | `Client`, `Server` | Requests, each answered with one response or a stream |
| `Blackboard` | `Writer`, `Reader` | Shared state: the latest value of each key |

A `WaitSet` sleeps on any number of these ports and timers at once, except those of a `Blackboard`, which never wait.

## Use

The first argument is the directory for the shared memory. Use `/dev/shm` on Linux and, for example, `/tmp` on macOS.

```rust
@derive(Eq, Show, bind.Pack)
struct Scan { stamp: u64, frame: str, ranges: Vec<f32> }

let config = bloodoryx.TopicConfig { payload_bytes: 4096, format: 1 }

// One process
let p = bloodoryx.Publisher.new(bloodoryx.Topic.open_or_create("/dev/shm", "lidar", config)?)?
defer bloodoryx.Publisher.close(move p)
let _ = p.publish(Scan { stamp: 1, frame: "front", ranges: [0.5, 0.7] })?

// Another process
let s = bloodoryx.Subscriber.new(bloodoryx.Topic.open_or_create("/dev/shm", "lidar", config)?)?
defer bloodoryx.Subscriber.close(move s)
if s.wait(.None)? { let scan = s.take<Scan>()? }
```

- **Values:** any type with `@derive(bind.Pack)`. `publish` and `take` are for topics; `ask`, `respond`, `respond_more` and `take` are for requests. `write` and `read` do the same for a draft or sample that you hold.
- **Size:** `payload_bytes_for(value)` says what a value needs. A larger one fails with `TooLarge`.
- **Changed types:** raise `format`, and programs with the old type can't open the service any more. A payload that doesn't fit the wanted type fails with `WrongType`.
- **Without a copy:** `draft`, `write_u64` and `send`, then `receive`, `read_u64` and `release`, work directly in shared memory.
- **Receive:** `take` and `receive` never wait. `wait(timeout)` sleeps until there is something, and `.None` waits forever.
- **Events:** `notifier.notify(3)`, and `listener.wait(timeout)` answers `Event { id: 3, times: 1 }`.
- **Requests:** `client.ask(value)`. The server calls `receive`, `read` and `respond`, or `respond_more` for all responses but the last. `client.take` answers `.Value { id, last, value }` for a response. It answers `.Ended { end }` when no more responses will come although not every server sent a last one, and `end` counts the servers that `answered`, `dropped` the request or are `gone`. If you use `receive` instead of `take`, call `ended` too.
- **Shared state:** `Writer.new(board, [0, 1])` takes keys 0 and 1, and `writer.write(0, value)` replaces a value. `reader.read<T>(0)` answers the latest one, or `None` before the first write. `writes(key)` counts the writes, so you can see whether there is a new value. `write_u64s` and `read_u64s` are for plain numbers.
- **Several ports:** name the ports in every round, then wait once. Afterwards, receive from each port until it has nothing left.

  ```rust
  while true {
      let _ = camera.watch(mut set)?
      let _ = door.watch(mut set)?
      let _ = tick.watch(mut set)
      let _ = set.wait(.None)?
      // receive ...
  }
  ```

  `Timer.new(period)` is due once per period. Call `restart` for each message to notice when messages stop.
- **Services:** `discover(root)` lists them with settings and live ports. `clean(root)` deletes those that no process has open.

Drafts, samples, requests and responses are linear, so code that forgets to send or release one doesn't compile. Functions need several `std.sys` services; `needs { std.sys.Host }` covers them all.

## Demo

```sh
blood test
blood build bloodoryx.demo.main -o bx
./bx pong & ./bx ping          # latency while polling
./bx ponging & ./bx napping    # latency while sleeping
./bx typed & ./bx typing       # latency of whole values
./bx serve & ./bx call         # request-response
./bx hear & ./bx raise         # events
./bx refuse & ./bx lose        # requests that are dropped; also with quit or hang
./bx set & ./bx get            # blackboard, with every value checked
./bx hub & (./bx pub & ./bx raise & ./bx call)   # all at once, through a WaitSet
./bx list
```

## Names

| iceoryx2 | bloodoryx |
|---|---|
| Node, service builder, port factory | `Topic`, `EventService`, `Rpc` with `open_or_create` |
| `SampleMut`, `loan` | `Draft`, `draft` |
| Subscriber max borrowed samples | `max_held` |
| Publisher max loaned samples | `max_drafts` |
| `ActiveRequest`, `PendingResponse` | `Request`, `Response` |
| Blackboard entry handles | Keys are numbers: `write(key, value)`, `read(key)` |
| `WaitSet` attachments and guards | `port.watch(mut set)` in every round |
| `WaitSet` interval, deadline | `Timer`, `Timer` with `restart` |

## How it works

- **Registry:** each service has a small segment with its settings and ports. Ports change it under a file lock; sending and receiving only read it.
- **Samples:** a publisher owns a segment with its payload chunks and two queues for each subscriber, one for sent chunks and one for returned chunks. The queues need only acquire loads and release stores.
- **Sleeping:** a receiver writes a ticket to the registry, looks at its queues once more, and waits on a Unix socket. A sender reads the ticket after it stored its data, and writes one byte if there is one. A receiver that is awake costs no system call. All ports in a `WaitSet` share one socket. The sockets are in the service's directory, or in `/tmp` if its path is too long for a socket.
- **Events:** each notifier has counters that only it writes. A listener compares them with what it last saw, so events can't overflow.
- **Requests:** two topics, one in each direction, with a header in front of each payload. A server gives a request's chunk back when it's done, so the client learns that a request ended even if there was no response.
- **Blackboards:** each key has two buffers and a count of its writes. The writer fills the buffer that isn't the latest, so a reader never waits, even if the writer dies in the middle. A reader copies the value, and copies again if the count shows that its buffer was reused meanwhile.
- **Crashes:** each port holds a file lock that the kernel drops when the process dies. The next port to connect, or `discover`, removes the dead one, and publishers then take back its chunks.

## Limits

- **A full buffer drops the newest sample.** iceoryx2 overwrites the oldest by default ("safe overflow"). That needs compare-and-swap on shared memory, which Blood 0.0.26 offers only inside `std`.
- **Typed payloads are copied** once on each side. Blood has no public way to use shared memory as a struct or slice.
- **`format` is up to you.** Two structs with the same field types look the same, so a wrong type isn't always noticed.
- **History needs the publisher.** A new subscriber gets it at the publisher's next `draft`, `send` or `refresh`, and it's gone once the publisher closes.
- **A client notices a killed server only after about 100 ms.** Nobody is left to wake it, so it checks from time to time while it has open requests. That also wakes a `WaitSet` that watches the client.
- **A `WaitSet` takes ports and timers only,** not sockets or other file descriptors. Its ports must share a root directory.
- A sender that dies between storing data and ringing leaves its receiver asleep until the next message.
- **All values of a blackboard have the same maximum size,** and nothing wakes a reader when a value changes. Send an event as well if you need that.
- `clean` leaves empty lock files behind.

## License

[Apache License 2.0](LICENSE), the same as iceoryx2. bloodoryx is an independent project and isn't affiliated with Eclipse iceoryx.
