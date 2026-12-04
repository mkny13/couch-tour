package dev.mike.couchtour

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithTag
import org.junit.Assert.assertFalse
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** #903: Home must show a spinner (not empty shelves) until the artist catalog resolves. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class HomeLoadingUiTest {
    @get:Rule
    val compose = createComposeRule()

    @Test
    fun `spinner is present while loading and gone once loaded`() {
        var loading by mutableStateOf(true)
        compose.setContent { HomeLoadingIndicator(loading) }

        compose.onNodeWithTag(A11yTags.HOME_LOADING).assertExists()

        loading = false
        compose.waitForIdle()
        assertFalse(compose.onNodeWithTag(A11yTags.HOME_LOADING).exists())
    }
}
