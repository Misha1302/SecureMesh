package com.example.securemesh_client;

/** One fixed-length transfer per characteristic transaction. Each write fits the minimum ATT MTU. */
final class NearbyFrames {
    private static final int PAYLOAD = 19; // 20-byte ATT value minus the offset
    private static final int MAX_BYTES = 96;
    private final byte[] bytes;
    private int position;

    NearbyFrames(int size) {
        if (size != 32 && size != 64 && size != MAX_BYTES) {
            throw new IllegalArgumentException("Unexpected nearby message size");
        }
        bytes = new byte[size];
    }

    static byte[] fragment(byte[] source, int offset) {
        if ((source.length != 32 && source.length != 64 && source.length != MAX_BYTES)
                || offset < 0 || offset >= source.length || offset % PAYLOAD != 0) {
            throw new IllegalArgumentException("Invalid fragment offset or message size");
        }
        int count = Math.min(PAYLOAD, source.length - offset);
        byte[] frame = new byte[count + 1];
        frame[0] = (byte) offset;
        System.arraycopy(source, offset, frame, 1, count);
        return frame;
    }

    /** Caller discards the entire transaction on a rejected write, disconnect or timeout. */
    boolean append(byte[] frame) {
        int count = Math.min(PAYLOAD, bytes.length - position);
        if (count == 0 || frame.length != count + 1 || Byte.toUnsignedInt(frame[0]) != position) {
            return false;
        }
        System.arraycopy(frame, 1, bytes, position, count);
        position += count;
        return true;
    }

    boolean complete() {
        return position == bytes.length;
    }

    byte[] result() {
        if (!complete()) throw new IllegalStateException("Incomplete nearby message");
        return bytes.clone();
    }
}
