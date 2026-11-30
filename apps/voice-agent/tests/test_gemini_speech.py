"""The ears (docs/design/voice-core.md section 3): the worker says when speech starts and ends, so the final words do
not wait for the provider's own silence timer. No network: the live session is a fake."""
import asyncio
from types import SimpleNamespace as NS

from livekit import rtc
from livekit.agents import stt

from orb_voice.providers.gemini_speech import Ears


class FakeLive:
    def __init__(self):
        self.sent: list[str] = []
        self.config = None
        self.inbox: asyncio.Queue = asyncio.Queue()

    def connect(self, model, config):
        self.model, self.config = model, config
        live = self

        class Session:
            async def __aenter__(self):
                return self

            async def __aexit__(self, *a):
                return False

            async def send_realtime_input(self, **kw):
                (key,) = kw
                live.sent.append(key)
                if key == "activity_end":  # the provider answers the finished activity
                    await live.inbox.put(NS(server_content=NS(interim_input_transcription=None,
                                                              input_transcription=NS(text=" draw a mango ",
                                                                                     language_code="en-IN"),
                                                              turn_complete=False, generation_complete=True)))

            async def receive(self):
                while True:
                    m = await live.inbox.get()
                    yield m
                    if m.server_content.turn_complete:  # never sent by the transcription model (measured)
                        return

        return Session()


def frame():
    return rtc.AudioFrame(b"\x00\x00" * 320, 16000, 1, 320)


def test_ears_send_activity_from_livekits_flush_and_give_interims_and_finals():
    live = FakeLive()

    async def go():
        ears = Ears(connect=live.connect, vocabulary=["orb"])
        assert ears.capabilities.manual_flush and ears.capabilities.streaming
        stream = ears.stream()
        events = []

        async def read():
            async for ev in stream:
                events.append(ev)

        reader = asyncio.create_task(read())
        stream.push_frame(frame())
        stream.push_frame(frame())
        await asyncio.sleep(0.05)
        await live.inbox.put(NS(server_content=NS(interim_input_transcription=NS(text="draw a", language_code=None),
                                                  input_transcription=None, turn_complete=False)))
        await asyncio.sleep(0.05)
        stream.flush()  # LiveKit: the turn ends here
        stream.push_frame(frame())  # the next speech comes at once: its activity waits for the last words
        await asyncio.sleep(0.05)
        await asyncio.sleep(0.05)
        stream.end_input()
        await asyncio.wait_for(reader, 2)
        return events

    events = asyncio.run(go())
    assert live.sent == ["activity_start", "audio", "audio", "activity_end", "activity_start", "audio",
                         "activity_end"]
    kinds = [(e.type, e.alternatives[0].text) for e in events if e.alternatives]
    assert (stt.SpeechEventType.INTERIM_TRANSCRIPT, "draw a") in kinds
    assert (stt.SpeechEventType.FINAL_TRANSCRIPT, "draw a mango") in kinds
    cfg = live.config
    assert cfg.realtime_input_config.automatic_activity_detection.disabled
    assert cfg.input_audio_transcription.custom_vocabulary == ["orb"]
    assert live.model == "gemini-3.5-transcribe-live"


def test_a_dropped_session_reconnects_instead_of_going_deaf():
    from livekit.agents import APIConnectOptions

    lives = [FakeLive(), FakeLive()]
    calls = []

    def connect(model, config):
        live = lives[len(calls)]
        calls.append(live)
        session = live.connect(model, config)
        if len(calls) == 1:  # the provider closes the first session (its 10-minute cap, a network drop)
            async def dead():
                raise ConnectionError("socket closed")
                yield
            session.receive = dead
        return session

    async def go():
        stream = Ears(connect=connect).stream(conn_options=APIConnectOptions(max_retry=2, retry_interval=0.01))
        events = []

        async def read():
            async for ev in stream:
                events.append(ev)

        reader = asyncio.create_task(read())
        stream.push_frame(frame())
        await asyncio.sleep(0.2)
        stream.push_frame(frame())
        stream.flush()
        await asyncio.sleep(0.1)
        stream.end_input()
        await asyncio.wait_for(reader, 3)
        return events

    events = asyncio.run(go())
    assert len(calls) == 2
    assert any(e.alternatives and e.alternatives[0].text == "draw a mango" for e in events)
