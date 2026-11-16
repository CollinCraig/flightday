package com.collin.omarchywall

import org.junit.Assert.*
import org.junit.Test

class RemoteKeysTest {
    @Test fun dpadAndSelectHaveDownAndUp() {
        for ((code,key) in mapOf(19 to "ArrowUp",20 to "ArrowDown",21 to "ArrowLeft",22 to "ArrowRight",23 to "Enter",66 to "Enter",160 to "Enter",4 to "BrowserBack",85 to "MediaPlayPause",90 to "MediaFastForward")) {
            assertTrue(RemoteKeys.script(code,0,0)!!.contains("keydown"))
            assertTrue(RemoteKeys.script(code,1,0)!!.contains("keyup"))
            assertTrue(RemoteKeys.script(code,0,0)!!.contains("key:'$key'"))
        }
    }
    @Test fun repeatsRetainHoldAndSystemKeysPassThrough() {
        assertTrue(RemoteKeys.script(23,0,1)!!.contains("repeat:true"))
        assertTrue(RemoteKeys.script(23,1,0)!!.contains("repeat:false"))
        for(code in listOf(3,24,25,26,164,223)) assertNull(RemoteKeys.script(code,0,0))
        assertNull(RemoteKeys.script(23,2,0))
    }
    @Test fun canceledReleaseCannotActivate() {
        assertTrue(RemoteKeys.script(23,1,0,true)!!.contains("fdCanceled:true"))
    }
}
