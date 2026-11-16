package com.collin.omarchywall

import org.junit.Assert.*
import org.junit.Test

class DreamRemoteKeysTest {
    @Test fun ordinaryDreamDownExitsWithoutInjection() {
        val keys = DreamRemoteKeys(); keys.start()
        for (code in listOf(19,20,21,22,23,66,4,85,90,82)) {
            val d = keys.route(code,0,0)
            assertEquals(DreamRemoteKeys.Action.EXIT,d.action); assertNull(d.script)
            assertNull(keys.route(code,1,0).script)
        }
    }
    @Test fun targetedAlarmInjectsDownUpAndRepeat() {
        val keys = DreamRemoteKeys(); keys.start(); keys.setAlarmActive(true)
        for (code in listOf(19,20,21,22,23,66,4,85,90)) for (action in listOf(0,1)) {
            val d = keys.route(code,action,1)
            assertEquals(DreamRemoteKeys.Action.INJECT,d.action)
            assertEquals(RemoteKeys.script(code,action,1),d.script)
        }
        keys.setAlarmActive(false); assertEquals(DreamRemoteKeys.Action.EXIT,keys.route(23,0,0).action)
    }
    @Test fun lifecycleClearRefusesLateBridgeUpdatesUntilRestart() {
        val keys=DreamRemoteKeys(); keys.start();keys.setAlarmActive(true);keys.clear();keys.setAlarmActive(true)
        assertEquals(DreamRemoteKeys.Action.EXIT,keys.route(23,0,0).action)
        keys.start();assertEquals(DreamRemoteKeys.Action.EXIT,keys.route(23,0,0).action)
        keys.setAlarmActive(true);assertEquals(DreamRemoteKeys.Action.INJECT,keys.route(23,0,0).action)
    }
    @Test fun systemKeysNeverExitOrInject() {
        val keys=DreamRemoteKeys();keys.start()
        for(active in listOf(false,true)) {keys.setAlarmActive(active);for(code in listOf(3,24,25,26,164,177,179,181,223,224)) {
            val d=keys.route(code,0,0);assertEquals(DreamRemoteKeys.Action.SYSTEM,d.action);assertNull(d.script)
        }}
    }
}
