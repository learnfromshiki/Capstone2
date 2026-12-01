'use client';

import StarRating from './StarRating';
import LikeButton from './LikeButton';
import Img from '@/components/ui/Img';
import CategoryIcon from './CategoryIcon';
import { formatSold, saleInfo } from '@/lib/shopFeatures';
import { formatPeso } from '@/lib/orders';

export default function ProductCard({
  product,
  onAddToCart,
  onBuyNow,
  onViewDetails,
  sellerInfo,
  reviewSummary,
  onViewShop,
  sold = 0,
  liked = false,
  onToggleLike,
  categoryInfo,
}) {
  // One reading of the stock for the badge, the label and the buttons, so they
  // can never disagree about whether something is sold out.
  const stock = Number(product.stock) || 0;
  const sale = saleInfo(product);
  const categoryIcons = {
    handicrafts: '🧺',
    food: '🍽️',
    souvenirs: '🎁',
    weavings: '🧵',
    art: '🎨'
  };

  return (
    <div className="group flex h-full flex-col overflow-hidden rounded-xl border border-gray-200 bg-white transition-all duration-300 hover:-translate-y-1 hover:border-blue-300 hover:shadow-2xl">
      {/* Product Image */}
      <div
        className="relative aspect-[4/3] w-full flex-shrink-0 cursor-pointer overflow-hidden bg-gradient-to-br from-gray-100 to-gray-200"
        onClick={() => onViewDetails && onViewDetails(product)}
        role="button"
        tabIndex={0}
        aria-label={`View details for ${product.name}`}
        onKeyDown={(event) => {
          // Only the photo box itself: Enter on the ♡ button inside it must
          // not also open the product.
          if (event.target !== event.currentTarget) return;
          if (event.key === 'Enter' || event.key === ' ') {
            event.preventDefault();
            if (onViewDetails) onViewDetails(product);
          }
        }}
      >
        {product.image_url ? (
          <Img
            src={product.image_url}
            alt={product.name}
            sizes="(min-width: 1024px) 33vw, (min-width: 640px) 50vw, 100vw"
            className="absolute inset-0 h-full w-full object-cover transition-transform duration-300 group-hover:scale-110"
          />
        ) : (
          <div className="w-full h-full flex flex-col items-center justify-center text-gray-400">
            <svg className="w-20 h-20 mb-2" fill="none" stroke="currentColor" viewBox="0 0 24 24">
              <path strokeLinecap="round" strokeLinejoin="round" strokeWidth={1.5} d="M4 16l4.586-4.586a2 2 0 012.828 0L16 16m-2-2l1.586-1.586a2 2 0 012.828 0L20 14m-6-6h.01M6 20h12a2 2 0 002-2V6a2 2 0 00-2-2H6a2 2 0 00-2 2v12a2 2 0 002 2z" />
            </svg>
            <span className="text-xs font-medium">No image available</span>
          </div>
        )}
        
        {/* Category Badge */}
        {product.category && (
          <div className="absolute bottom-3 left-3 bg-white/95 backdrop-blur-sm text-gray-900 text-xs px-3 py-1.5 rounded-full font-semibold shadow-lg flex items-center gap-1">
            <span className="inline-flex">
              <CategoryIcon icon={categoryInfo?.icon || categoryIcons[product.category]} fallback="🏷️" className="h-4 w-4" />
            </span>
            <span>{categoryInfo?.label || product.category.replace(/-/g, ' ').replace(/w/g, (c) => c.toUpperCase())}</span>
          </div>
        )}

        {onToggleLike && (
          <div className="absolute right-2 top-2">
            <LikeButton liked={liked} onToggle={() => onToggleLike(product)} productName={product.name} />
          </div>
        )}

        {sale && stock > 0 && (
          <div className="absolute bottom-3 right-3 rounded-md bg-red-600 px-2 py-1 text-xs font-bold text-white shadow">
            -{sale.percent}%
          </div>
        )}

        {/* Stock Badge. Read through Number() so a stock of null, or of "0"
            coming back from the database as text, still counts as sold out. */}
        {stock > 0 && stock <= 5 && (
          <div className="absolute top-3 left-3 bg-amber-100 text-amber-900 text-xs px-3 py-1.5 rounded-full font-bold shadow-md ring-1 ring-amber-300">
            Only {stock} left!
          </div>
        )}
        {stock <= 0 && (
          <>
            <div className="absolute inset-0 bg-white/60" aria-hidden="true" />
            <div className="absolute top-3 left-3 bg-red-500 text-white text-xs px-3 py-1.5 rounded-full font-bold shadow-lg">
              Sold Out
            </div>
          </>
        )}
      </div>

      {/* Product Info */}
      <div className="flex flex-1 flex-col p-4">
        <button
          type="button"
          onClick={() => onViewDetails && onViewDetails(product)}
          className="mb-1.5 line-clamp-2 w-full text-left text-base font-bold text-gray-900 transition-colors group-hover:text-blue-600"
        >
          {product.name}
        </button>

        {((reviewSummary && reviewSummary.count > 0) || sold > 0) && (
          <div className="mb-2 flex flex-wrap items-center gap-2">
            {reviewSummary && reviewSummary.count > 0 && (
              <>
                <StarRating rating={reviewSummary.average} />
                <span className="text-sm font-semibold text-gray-800">
                  {reviewSummary.average.toFixed(1)}
                </span>
                <span className="text-xs text-gray-500">({reviewSummary.count})</span>
              </>
            )}
            {sold > 0 && (
              <span className="text-xs text-gray-500">
                {reviewSummary && reviewSummary.count > 0 && <span className="mr-2 text-gray-300">|</span>}
                {formatSold(sold)} sold
              </span>
            )}
          </div>
        )}
        
        {/* Seller Badge */}
        {sellerInfo && (
          <div className="flex items-center gap-2 mb-2 pb-2 border-b border-gray-100">
            <div className="w-5 h-5 bg-gradient-to-br from-blue-500 to-blue-600 rounded-full flex items-center justify-center flex-shrink-0">
              <svg className="w-3 h-3 text-white" fill="currentColor" viewBox="0 0 20 20">
                <path fillRule="evenodd" d="M10 9a3 3 0 100-6 3 3 0 000 6zm-7 9a7 7 0 1114 0H3z" clipRule="evenodd" />
              </svg>
            </div>
            <div className="flex-1 min-w-0">
              <p className="text-xs text-gray-500">Sold by</p>
              {onViewShop ? (
                <button
                  type="button"
                  onClick={(event) => {
                    event.stopPropagation();
                    onViewShop();
                  }}
                  title={`Visit ${sellerInfo.business_name}`}
                  className="block w-full truncate text-left text-sm font-semibold text-blue-600 underline-offset-2 hover:underline"
                >
                  {sellerInfo.business_name}
                </button>
              ) : (
                <p className="text-sm font-semibold text-blue-600 truncate">{sellerInfo.business_name}</p>
              )}
            </div>
          </div>
        )}
        
        {product.artisan_name && (
          <div className="flex items-center gap-2 mb-3">
            <div className="w-6 h-6 bg-blue-100 rounded-full flex items-center justify-center">
              <svg className="w-4 h-4 text-blue-600" fill="currentColor" viewBox="0 0 20 20">
                <path fillRule="evenodd" d="M10 9a3 3 0 100-6 3 3 0 000 6zm-7 9a7 7 0 1114 0H3z" clipRule="evenodd" />
              </svg>
            </div>
            <div>
              <p className="text-xs text-gray-500">Artisan</p>
              <p className="text-sm text-gray-700 font-medium">
                {product.artisan_name}
              </p>
            </div>
          </div>
        )}

        <p className="line-clamp-2 text-sm text-gray-600">
          {product.description || 'Authentic Daet product handcrafted with care'}
        </p>

        {/* Price, stock and the buttons: one block pinned to the bottom of the
            card by mt-auto. Without it the buttons floated at whatever height
            the text above them happened to end, and no two cards in a row
            lined up. */}
        <div className="mt-auto pt-3">
        <div className="mb-3 flex items-end justify-between border-b border-gray-100 pb-3">
          <div>
            <p className="text-xs text-gray-500 mb-1">Price</p>
            <span className="text-2xl font-bold text-blue-700">
              ₱{formatPeso(Number(product.price || 0))}
            </span>
            {sale && (
              <span className="ml-2 text-sm text-gray-400 line-through">₱{formatPeso(sale.original)}</span>
            )}
          </div>
          <div className="text-right">
            <p className="text-xs text-gray-500 mb-1">Stock</p>
            <span className={`text-sm font-bold ${stock > 5 ? 'text-green-600' : stock > 0 ? 'text-yellow-600' : 'text-red-600'}`}>
              {stock > 0 ? `${stock} available` : 'Out of stock'}
            </span>
          </div>
        </div>

        {/* Buy now + Add to cart */}
        {stock > 0 ? (
          <div className="flex gap-2">
            <button
              onClick={() => onAddToCart(product)}
              className="flex-1 min-h-[44px] px-3 rounded-lg text-sm font-bold border-2 border-blue-600 text-blue-600 hover:bg-blue-50 transition-colors flex items-center justify-center gap-1.5 whitespace-nowrap"
            >
              <svg className="w-4 h-4 flex-shrink-0" fill="none" stroke="currentColor" viewBox="0 0 24 24">
                <path strokeLinecap="round" strokeLinejoin="round" strokeWidth={2} d="M3 3h2l.4 2M7 13h10l4-8H5.4M7 13L5.4 5M7 13l-2.293 2.293c-.63.63-.184 1.707.707 1.707H17m0 0a2 2 0 100 4 2 2 0 000-4zm-8 2a2 2 0 11-4 0 2 2 0 014 0z" />
              </svg>
              Add to Cart
            </button>
            <button
              onClick={() => (onBuyNow ? onBuyNow(product) : onAddToCart(product))}
              className="flex-1 min-h-[44px] px-3 rounded-lg text-sm font-bold bg-blue-600 text-white hover:bg-blue-700 shadow-sm transition-colors flex items-center justify-center gap-1.5 whitespace-nowrap"
            >
              <svg className="w-4 h-4 flex-shrink-0" fill="none" stroke="currentColor" viewBox="0 0 24 24">
                <path strokeLinecap="round" strokeLinejoin="round" strokeWidth={2} d="M13 10V3L4 14h7v7l9-11h-7z" />
              </svg>
              Buy Now
            </button>
          </div>
        ) : (
          <button
            disabled
            className="flex min-h-[44px] w-full cursor-not-allowed items-center justify-center gap-2 rounded-lg bg-gray-200 text-sm font-bold text-gray-400"
          >
            <svg className="h-4 w-4 flex-shrink-0" fill="none" stroke="currentColor" viewBox="0 0 24 24">
              <path strokeLinecap="round" strokeLinejoin="round" strokeWidth={2} d="M6 18L18 6M6 6l12 12" />
            </svg>
            Out of Stock
          </button>
        )}
        </div>
      </div>
    </div>
  );
}
