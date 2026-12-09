package com.brightline.itsm.common.model;

import java.time.Instant;

/** The health of one service, as Brightline's in-house health API reports it. */
public record Health(String key, String name, String status, Instant since, double errorRate,
        String causeChange) {
}
