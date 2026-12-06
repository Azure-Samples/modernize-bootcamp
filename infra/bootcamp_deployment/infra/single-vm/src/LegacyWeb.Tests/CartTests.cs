using eShopLite.StoreFx.Models;
using Microsoft.VisualStudio.TestTools.UnitTesting;

namespace LegacyWeb.Tests
{
    [TestClass]
    public class CartTests
    {
        [TestMethod]
        public void RepeatedProductAddsMergeQuantitiesAndCalculateTotal()
        {
            var cart = new Cart();
            var product = new Product { Id = 1, Name = "Hiking Poles", Price = 24.99m };

            cart.Add(product, 2);
            cart.Add(product, 1);
            cart.Add(new Product { Id = 2, Name = "Camping Tent", Price = 99.99m }, 1);

            Assert.AreEqual(2, cart.Items.Count);
            Assert.AreEqual(4, cart.ItemCount);
            Assert.AreEqual(174.96m, cart.Total);
        }

        [TestMethod]
        public void SettingQuantityToZeroRemovesProduct()
        {
            var cart = new Cart();
            cart.Add(new Product { Id = 1, Price = 19.99m }, 2);

            cart.SetQuantity(1, 0);

            Assert.IsTrue(cart.IsEmpty);
            Assert.AreEqual(0m, cart.Total);
        }
    }
}
