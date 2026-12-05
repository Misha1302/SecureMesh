package com.example.securemesh_client;

import java.util.Arrays;
import java.util.Random;

public final class NearbySealedFramesTest {
    private static void require(boolean valid) {
        if (!valid) throw new AssertionError();
    }

    public static void main(String[] args) {
        for (int length : new int[]{30, 32, 33, 401, 4095, 4096}) {
            byte[] packet = new byte[length];
            new Random(length).nextBytes(packet);
            NearbySealedFrames receiver = new NearbySealedFrames();
            for (int offset = 0; offset < length;) {
                byte[] frame = NearbySealedFrames.fragment(packet, offset);
                require(frame.length <= 20);
                require(receiver.take() == null);
                require(receiver.append(frame));
                offset += NearbySealedFrames.dataSize(frame);
            }
            require(Arrays.equals(receiver.take(), packet));
            require(receiver.take() == null);
        }
        byte[] source = new byte[401];
        byte[] start = NearbySealedFrames.fragment(source, 0);
        byte[] next = NearbySealedFrames.fragment(source, 16);
        NearbySealedFrames outOfOrder = new NearbySealedFrames();
        require(!outOfOrder.append(next));
        require(!outOfOrder.append(start));
        NearbySealedFrames replay = new NearbySealedFrames();
        require(replay.append(start));
        require(!replay.append(start));
        require(replay.take() == null);
        NearbySealedFrames mismatch = new NearbySealedFrames();
        require(mismatch.append(start));
        next[1]++;
        require(!mismatch.append(next));
        NearbySealedFrames oversized = new NearbySealedFrames();
        start[0] = 17;
        require(!oversized.append(start));
        require(oversized.take() == null);
        require(!NearbySealedFrames.validLength(29));
        require(!NearbySealedFrames.validLength(4097));
    }
}
