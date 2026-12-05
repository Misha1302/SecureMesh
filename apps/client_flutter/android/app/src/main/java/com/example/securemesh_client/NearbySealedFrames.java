package com.example.securemesh_client;

/** Frames one opaque Nearby v1 packet in writes that fit the minimum ATT MTU. */
final class NearbySealedFrames {
    static final int MAX_BYTES = 4096;
    static final int MIN_BYTES = 30; // version, nonce, tag and nonempty ciphertext
    private static final int HEADER = 4;
    private static final int DATA = 20 - HEADER;

    private byte[] packet;
    private int position;
    private boolean closed;

    static boolean validLength(int size) {
        return size >= MIN_BYTES && size <= MAX_BYTES;
    }

    static byte[] fragment(byte[] source, int offset) {
        if (!validLength(source.length) || offset < 0 || offset >= source.length || offset % DATA != 0) {
            throw new IllegalArgumentException("Invalid Nearby packet or offset");
        }
        int data = Math.min(DATA, source.length - offset);
        byte[] frame = new byte[HEADER + data];
        frame[0] = (byte) (source.length >>> 8);
        frame[1] = (byte) source.length;
        frame[2] = (byte) (offset >>> 8);
        frame[3] = (byte) offset;
        System.arraycopy(source, offset, frame, HEADER, data);
        return frame;
    }

    static int dataSize(byte[] frame) {
        return frame.length - HEADER;
    }

    boolean append(byte[] frame) {
        if (closed) return false;
        if (frame == null || frame.length <= HEADER || frame.length > HEADER + DATA) return reject();
        int size = word(frame, 0);
        int offset = word(frame, 2);
        if (!validLength(size) || offset != position || offset >= size ||
                dataSize(frame) != Math.min(DATA, size - offset) ||
                (packet != null && packet.length != size)) return reject();
        if (packet == null) packet = new byte[size];
        System.arraycopy(frame, HEADER, packet, position, dataSize(frame));
        position += dataSize(frame);
        return true;
    }

    private static int word(byte[] frame, int offset) {
        return (Byte.toUnsignedInt(frame[offset]) << 8) | Byte.toUnsignedInt(frame[offset + 1]);
    }

    private boolean reject() {
        close();
        return false;
    }

    byte[] take() {
        if (closed || packet == null || position != packet.length) return null;
        byte[] result = packet;
        close();
        return result;
    }

    void close() {
        closed = true;
        packet = null;
    }
}
