package com.brightline.itsm.common.store;

import java.util.List;
import java.util.Optional;

import com.brightline.itsm.common.model.Health;

/** The service-health operations (always in memory: it stands for Brightline's in-house API). */
public interface HealthStore {

    List<Health> all();

    /** By service name, case-insensitive. */
    Optional<Health> get(String name);
}
