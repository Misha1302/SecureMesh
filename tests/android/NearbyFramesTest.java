package com.example.securemesh_client;

import java.util.Arrays;

public final class NearbyFramesTest {
    private static void require(boolean value) {
        if (!value) throw new AssertionError();
    }

    private static void exercise(int length) {
        byte[] source = new byte[length];
        for (int i = 0; i < length; i++) source[i] = (byte)(i * 3);
        NearbyFrames receiver = new NearbyFrames(length);
        for (int offset = 0; offset < length;) {
            byte[] frame = NearbyFrames.fragment(source, offset);
            require(frame.length <= 20);
            require(!receiver.complete());
            try {
                receiver.result();
                throw new AssertionError("exposed incomplete frame");
            } catch (IllegalStateException expected) { }
            require(!receiver.append(new byte[0]));
            require(!receiver.append(Arrays.copyOf(frame, frame.length - 1)));
            require(!receiver.append(Arrays.copyOf(frame, frame.length + 1)));
            byte[] wrongOffset = frame.clone();
            wrongOffset[0]++;
            require(!receiver.append(wrongOffset));
            require(receiver.append(frame));
            require(!receiver.append(frame));
            offset += frame.length - 1;
        }
        require(receiver.complete());
        require(Arrays.equals(source, receiver.result()));
        // A disconnected receiver cannot resume another session's partial payload.
        require(!new NearbyFrames(length).append(NearbyFrames.fragment(source, 19)));
    }

    public static void main(String[] args) {
        for (int length : new int[]{32, 64, 96}) exercise(length);
        for (int length : new int[]{0, 31, 33, 65, 97, Integer.MAX_VALUE}) {
            try {
                new NearbyFrames(length);
                throw new AssertionError("accepted unknown length");
            } catch (IllegalArgumentException expected) { }
        }
        System.out.println("Nearby 32/64/96-byte frames and invalid sequences passed");
    }
}
