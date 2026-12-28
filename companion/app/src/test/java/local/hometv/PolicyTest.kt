package local.hometv

import android.content.pm.PackageInstaller.SessionParams
import org.junit.Assert.*
import org.junit.Test

class PolicyTest {
    @Test fun embeddedFirstButOnlyExplicitActionCanInstallLiving() {
        assertEquals(listOf(Target.LIVING, Target.SELF, Target.PLAYER), checkOrder(false))
        assertEquals(listOf(Target.LIVING), checkOrder(true))
        assertEquals(SessionParams.USER_ACTION_REQUIRED, installAction(Target.LIVING, false))
        assertEquals(SessionParams.USER_ACTION_NOT_REQUIRED, installAction(Target.LIVING, true))
        assertFalse(canAutomate(Target.LIVING, null, null, false))
        assertTrue(canAutomate(Target.LIVING, Target.SELF.id, null, false))
        assertFalse(canAutomate(Target.LIVING, Target.SELF.id, "other", false))
        assertTrue(canAutomate(Target.LIVING, "other", Target.SELF.id, false))
        assertFalse(canAutomate(Target.LIVING, Target.SELF.id, null, true))
    }

    @Test fun tclFirstInstallRequiresManualUpdate() {
        assertFalse(canAutomate(Target.PLAYER, "com.tcl.MultiScreenInteraction_TV", null, false))
        assertFalse(canAutomate(Target.PLAYER, null, null, false))
    }

    @Test fun respectsUpdateOwnerAndFailure() {
        assertTrue(canAutomate(Target.PLAYER, Target.SELF.id, null, false))
        assertFalse(canAutomate(Target.PLAYER, Target.SELF.id, "other", false))
        assertTrue(canAutomate(Target.PLAYER, "other", Target.SELF.id, false))
        assertFalse(canAutomate(Target.PLAYER, Target.SELF.id, null, true))
        assertTrue(canAutomate(Target.SELF, null, null, false))
        assertFalse(canAutomate(Target.SELF, null, null, true))
    }
}
