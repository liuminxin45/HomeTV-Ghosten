package local.hometv

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Test
import java.io.ByteArrayOutputStream
import java.util.concurrent.CancellationException

class PackagesTest {
    private val app = Release(Target.PLAYER, 20408, "2.4.8", 3,
        "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")

    @Test fun onlyTheExplicitLocalButtonAllowsFirstInstallOfAnIdentifiedLivingPackage() {
        val living = app.copy(target = Target.LIVING, code = 2, name = "0.2.0")
        assertEquals("living.json", Target.LIVING.manifest)
        assertEquals("living.apk", Target.LIVING.apk)
        Target.LIVING.verifyIdentity("local.ghosten.living", Target.SELF.signer)
        assertThrows(IllegalArgumentException::class.java) {
            Target.LIVING.verifyIdentity("local.ghosten.living", Target.PLAYER.signer)
        }
        assertThrows(IllegalArgumentException::class.java) {
            Target.LIVING.verifyIdentity(Target.SELF.id, Target.SELF.signer)
        }
        living.requireUpgrade(0L, true)
        living.requireUpgrade(1L)
        assertThrows(IllegalArgumentException::class.java) { living.requireUpgrade(0L) }
        assertThrows(IllegalArgumentException::class.java) { living.requireUpgrade(2L, true) }
        assertThrows(IllegalArgumentException::class.java) { living.requireUpgrade(3L, true) }
        assertThrows(IllegalArgumentException::class.java) { app.requireUpgrade(0L, true) }
        assertThrows(IllegalArgumentException::class.java) { app.copy(target = Target.SELF).requireUpgrade(0L, true) }
    }

    @Test fun fixedChannelsAndSignersCannotBeInterchanged() {
        assertEquals("http://192.168.0.250:18765", UPDATE_ORIGIN)
        assertEquals("/latest.json", Target.SELF.manifest)
        assertEquals("/HomeTV.apk", Target.SELF.apk)
        assertEquals("/player.json", Target.PLAYER.manifest)
        assertEquals("/player.apk", Target.PLAYER.apk)
        val official = "936b3d7d5eec7d463454a240f18c9091cd96b0c3e37134ef7e6194e85e23386c"
        val local = "e020eeb79cf150c08885b7f079bd2a7cf0eeb2893bb864a6c1cd11d123ed72b3"
        Target.SELF.verifyIdentity("local.hometv", local)
        Target.PLAYER.verifyIdentity("com.ghosten.player", official)
        assertThrows(IllegalArgumentException::class.java) { Target.PLAYER.verifyIdentity("local.hometv", official) }
        assertThrows(IllegalArgumentException::class.java) { Target.PLAYER.verifyIdentity("com.ghosten.player", local) }
        assertThrows(IllegalArgumentException::class.java) { Target.SELF.verifyIdentity("local.hometv", official) }
        assertThrows(IllegalArgumentException::class.java) { Target.SELF.verifyIdentity("local.hometv", null) }
    }

    @Test fun updatesRequireAnInstalledOlderVersion() {
        app.requireUpgrade(20407L)
        for (version in listOf(0L, 20408L, 20409L, Long.MAX_VALUE)) {
            assertThrows(IllegalArgumentException::class.java) { app.requireUpgrade(version) }
        }
        app.verifyVersion(20408L, "2.4.8")
        assertThrows(IllegalArgumentException::class.java) { app.verifyVersion(20409L, "2.4.8") }
        assertThrows(IllegalArgumentException::class.java) { app.verifyVersion(20408L, "2.4.7") }
    }

    @Test fun invalidReleaseFieldsAreRejected() {
        assertThrows(IllegalArgumentException::class.java) { app.copy(code = 0) }
        assertThrows(IllegalArgumentException::class.java) { app.copy(code = Long.MAX_VALUE) }
        assertThrows(IllegalArgumentException::class.java) { app.copy(name = "2\n4") }
        assertThrows(IllegalArgumentException::class.java) { app.copy(size = -1) }
        assertThrows(IllegalArgumentException::class.java) { app.copy(size = 268435457) }
        assertThrows(IllegalArgumentException::class.java) { app.copy(hash = "z".repeat(64)) }
    }

    @Test fun exactLengthAndHashAreBothRequired() {
        val output = ByteArrayOutputStream()
        app.copyVerified("abc".byteInputStream(), output) { true }
        assertArrayEquals("abc".toByteArray(), output.toByteArray())
        for (invalid in listOf("ab", "abd", "abcd")) {
            assertThrows(IllegalArgumentException::class.java) {
                app.copyVerified(invalid.byteInputStream(), ByteArrayOutputStream()) { true }
            }
        }
    }

    @Test fun cancelledDownloadStopsBeforeTheNextRead() {
        val output = ByteArrayOutputStream()
        val bytes = ByteArray(100000)
        assertThrows(CancellationException::class.java) {
            app.copy(size = bytes.size.toLong()).copyVerified(bytes.inputStream(), output) { output.size() == 0 }
        }
        assertEquals(65536, output.size())
    }
}
